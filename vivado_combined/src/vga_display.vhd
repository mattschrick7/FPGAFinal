library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fpga_pkg.all;

entity vga_display is
  port (
    clk, rst : in std_logic;
    disp_buf : in natural range 0 to 2;
    have_frame : in std_logic;
    vga_buf : out natural range 0 to 2;
    boxes : in box_array_t;
    m_req : out std_logic;
    m_addr : out sram_addr_t;
    m_ack : in std_logic;
    m_rdata : in byte_t;
    vga_r, vga_g, vga_b : out std_logic_vector(3 downto 0);
    vga_hs, vga_vs : out std_logic
  );
end entity;

architecture rtl of vga_display is
  -- Scan timing and the image/box snapshot used for one visible VGA frame

  constant FETCH_V0 : natural := 500;
  signal divider : unsigned(1 downto 0) := (others => '0');
  signal pix_en : std_logic := '0';
  signal h, v : unsigned(9 downto 0);
  signal active, hs, vs : std_logic;
  
  -- selected_buf tells frame_buffer_mgr which image must remain protected
  -- image_valid prevents uninitialized image RAM from being displayed
  signal selected_buf : natural range 0 to 2 := 0;
  signal image_valid : std_logic := '0';
  signal frame_base_reg : unsigned(SRAM_AW-1 downto 0) := (others => '0');
  signal active_boxes : box_array_t := (others => BOX_NONE);

  type line_ram_t is array(0 to 511) of std_logic_vector(15 downto 0);
  signal line_ram : line_ram_t;
  attribute ram_style : string;
  attribute ram_style of line_ram : signal is "block";
  signal ram_we : std_logic := '0';
  signal ram_wa, ram_ra : unsigned(8 downto 0) := (others => '0');
  signal ram_wdata, ram_q : std_logic_vector(15 downto 0) := (others => '0');

  -- A valid bit alone is insufficient: a bank might still contain an older
  -- row. The tag states WHICH source row has been completely stored there.
  type row_tags_t is array(0 to 1) of natural range 0 to FRAME_H-1;
  signal row_tags : row_tags_t := (others => 0);
  signal row_valid : std_logic_vector(1 downto 0) := "00";

  -- SRAM row-fetch state
  -- IDLE waits until the other bank can be reused; READ fetches 320 bytes;
  -- COMMIT waits for the final registered RAM write; DRAIN finishes an old
  -- outstanding SRAM read when a new frame snapshot supersedes its image.
  type fetch_state_t is (FETCH_IDLE, FETCH_READ, FETCH_COMMIT, FETCH_DRAIN);
  signal fetch_state : fetch_state_t := FETCH_IDLE;
  signal next_row : natural range 0 to FRAME_H := FRAME_H;
  -- next_row = FRAME_H is a sentinel meaning that nothing remains to fetch.
  signal load_row : natural range 0 to FRAME_H-1 := 0;
  signal byte_index : natural range 0 to LINE_BYTES-1 := 0;
  signal high_byte : byte_t := (others => '0');
  signal request_reg : std_logic := '0';
  signal address_reg : sram_addr_t := (others => '0');

  -- Output pipeline: keep RGB, blanking, and sync on the same pixel
  -- The synchronous RAM read settles between two 25 MHz pixel enables.
  -- Signals ending in 1 carry the matching pixel's metadata to stage 2.
  signal active1, hs1, vs1, hit1, image1, ready1 : std_logic := '0';
  signal bars1 : std_logic_vector(11 downto 0) := (others => '0');
  signal underflow_r : std_logic := '0'; -- internal sticky diagnostic for simulation

  -- Bounding boxes may extend past the right/bottom image edges. Clamp their
  -- far corners before testing pixels; invalid origins are rejected below.
  function clipped(a, limit : natural) return natural is
  begin
    if a > limit then return limit; else return a; end if;
  end;

begin
  -- Buffer ownership and the read-only SRAM request are visible to top.vhd.
  vga_buf <= selected_buf;
  m_req <= request_reg;
  m_addr <= address_reg;

  -- Pixel enable: one pulse for every three 75 MHz system-clock cycles (25 MHz)
  process(clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then divider <= (others => '0'); pix_en <= '0';
      else
        if divider = 2 then
          divider <= (others => '0');
        else
          divider <= divider + 1;
        end if;
        if divider = 2 then 
          pix_en <= '1'; 
        else 
          pix_en <= '0'; 
        end if;
      end if;
    end if;
  end process;

  timing : entity work.vga_timing
    port map(clk => clk, rst => rst, pix_en => pix_en, hcount => h, vcount => v,
             active => active, hsync => hs, vsync => vs, frame_start => open);

-- Frame selection and line fetching from external SRAM
  process(clk)
    variable bank : natural range 0 to 1;
  begin
    if rising_edge(clk) then
      -- A RAM write is requested for one clock after each complete pixel.
      ram_we <= '0';
      if rst = '1' then
        -- Reset control/valid bits, not the RAM array. Until an image arrives, the output pipeline selects its built-in color bars instead.
        selected_buf <= 0; 
        image_valid <= '0'; 
        active_boxes <= (others => BOX_NONE);
        frame_base_reg <= (others => '0');
        row_tags <= (others => 0); 
        row_valid <= "00";
        fetch_state <= FETCH_IDLE; 
        next_row <= FRAME_H; 
        load_row <= 0;
        byte_index <= 0; 
        high_byte <= (others => '0');
        request_reg <= '0'; 
        address_reg <= (others => '0');
        ram_wa <= (others => '0'); 
        ram_wdata <= (others => '0');
      elsif pix_en = '1' and h = 0 and v = FETCH_V0 then
        selected_buf <= disp_buf; 
        image_valid <= have_frame; 
        active_boxes <= boxes;
        frame_base_reg <= frame_addr(disp_buf); 
        row_valid <= "00";
        -- Invalidate both old rows and prepare to fetch source row zero.
        if have_frame = '1' then 
          next_row <= 0; 
        else 
          next_row <= FRAME_H; 
        end if;

        if (fetch_state = FETCH_READ or fetch_state = FETCH_DRAIN) and m_ack = '0' then
          fetch_state <= FETCH_DRAIN;
        else 
          request_reg <= '0'; 
          fetch_state <= FETCH_IDLE;
        end if;
      else
        case fetch_state is
          when FETCH_IDLE =>
            if next_row < FRAME_H and image_valid = '1' then
              -- Fetch row 0 during blanking. Fetch row N once source row N-1
              -- is on screen; bank N mod 2 is then free for the next image row.
              if next_row = 0 or (to_integer(v) < 480 and to_integer(v)/4 >= next_row-1) then
                load_row <= next_row; 
                byte_index <= 0;
                -- Hide a reused bank until all 160 new pixels are committed.
                row_valid(next_row mod 2) <= '0';
                address_reg <= std_logic_vector(frame_base_reg + to_unsigned(next_row*LINE_BYTES, SRAM_AW));
                request_reg <= '1'; 
                fetch_state <= FETCH_READ;
              end if;
            end if;
          when FETCH_READ =>
            -- Hold request and address until ack. Each ack returns ONE BYTE.
            if m_ack = '1' then
              -- RGB565 arrives high byte first. Pair two byte responses into
              -- one 16-bit pixel before writing the on-chip line buffer.
              if byte_index mod 2 = 0 then 
                high_byte <= m_rdata;
              else
                ram_we <= '1';
                -- Bank occupies the top address bit; x occupies the low eight.
                ram_wa <= to_unsigned((load_row mod 2)*256 + byte_index/2,9);
                ram_wdata <= high_byte & m_rdata;
              end if;
              if byte_index = LINE_BYTES-1 then
                -- Last low byte completed the row. Its RAM write happens
                -- on the next system-clock edge, handled by FETCH_COMMIT.
                request_reg <= '0'; fetch_state <= FETCH_COMMIT;
              else
                -- Back-to-back reads use the next byte's sequential address.
                byte_index <= byte_index + 1;
                address_reg <= std_logic_vector(frame_base_reg +
                  to_unsigned(load_row*LINE_BYTES + byte_index + 1,SRAM_AW));
              end if;
            end if;
          when FETCH_COMMIT =>
            -- The final registered RAM write commits on this same edge.
            -- Only now can the output pipeline treat this row as complete.
            bank := load_row mod 2;
            row_tags(bank) <= load_row; 
            row_valid(bank) <= '1';
            next_row <= load_row + 1; 
            fetch_state <= FETCH_IDLE;
          when FETCH_DRAIN =>
            -- Finish the protocol for the old image, but ignore its data.
            if m_ack = '1' then 
              request_reg <= '0'; 
              fetch_state <= FETCH_IDLE; 
            end if;
        end case;
      end if;
    end if;
  end process;

  -- Synchronous simple dual-port RAM: one write port and one read port
  process(clk)
  begin
    if rising_edge(clk) then
      if ram_we = '1' then 
        line_ram(to_integer(ram_wa)) <= ram_wdata; 
      end if;
      ram_q <= line_ram(to_integer(ram_ra));
    end if;
  end process;

  -- Pixel selection, rectangle borders, and final VGA output
  process(clk)
    variable x, y, bank, x0, y0, x1, y1 : natural;
    variable hit : std_logic;
    variable rgb : std_logic_vector(11 downto 0);
  begin
    if rising_edge(clk) then
      if rst = '1' then
        ram_ra <= (others => '0');
        active1 <= '0'; 
        hs1 <= '1'; 
        vs1 <= '1'; 
        hit1 <= '0';
        image1 <= '0'; 
        ready1 <= '0'; 
        bars1 <= (others => '0');
        underflow_r <= '0';
        vga_r <= x"0"; 
        vga_g <= x"0"; 
        vga_b <= x"0";
        vga_hs <= '1'; 
        vga_vs <= '1';
      elsif pix_en = '1' then
        -- Stage 1: address the source pixel, test boxes, and pipeline metadata.
        -- Divide h and v by four: each 160x120 source pixel becomes a 4x4 block on the 640x480 screen. v(2) selects the source row's bank.
        x := to_integer(h); 
        y := to_integer(v); bank := (y/4) mod 2;
        ram_ra <= v(2) & h(9 downto 2);
        active1 <= active; 
        hs1 <= hs; 
        vs1 <= vs; 
        image1 <= image_valid;
        ready1 <= '0';
        if x < 640 and y < 480 then
          -- Reject stale or incomplete bank contents instead of showing
          -- leftover pixels when SRAM has missed a line-fetch deadline.
          if row_valid(bank) = '1' and row_tags(bank) = y/4 then 
            ready1 <= '1';
          end if;
        end if;
        hit := '0';
        -- Test all valid boxes in VGA coordinates; do not upscale them again.
        -- A border hit from ANY box selects green. The interior stays visible.
        for i in 0 to MAX_BOXES-1 loop
          x0 := to_integer(active_boxes(i).x1); 
          y0 := to_integer(active_boxes(i).y1);
          x1 := clipped(to_integer(active_boxes(i).x2),639);
          y1 := clipped(to_integer(active_boxes(i).y2),479);
          if active_boxes(i).valid = '1' and x0 <= x1 and y0 <= y1 and
             x >= x0 and x <= x1 and y >= y0 and y <= y1 then
            -- Two pixels at each rectangle edge form the outline.
            if x <= x0+1 or x+1 >= x1 or y <= y0+1 or y+1 >= y1 then
              hit := '1'; 
            end if;
          end if;
        end loop;

        hit1 <= hit;
        -- Before the first completed frame, show eight 80-pixel color bars.
        if x < 80 then 
          bars1 <= x"FFF";
        elsif x < 160 then 
          bars1 <= x"FF0";
        elsif x < 240 then 
          bars1 <= x"0FF";
        elsif x < 320 then 
          bars1 <= x"0F0";
        elsif x < 400 then 
          bars1 <= x"F0F";
        elsif x < 480 then 
          bars1 <= x"F00";
        elsif x < 560 then 
          bars1 <= x"00F";
        else 
          bars1 <= x"000"; 
        end if;

        -- Stage 2: RAM data and sync refer to the same delayed coordinate.
        -- VHDL signal reads use the PREVIOUS stage-1 values here. That delay
        -- is intentional: the line RAM has now returned that pixel's data.
        vga_hs <= hs1; vga_vs <= vs1; rgb := x"000";
        if active1 = '1' then
          -- Select bars, a magenta underflow marker, a green box border,
          -- or the stored pixel. Outside active video, rgb remains black.
          if image1 = '0' then 
            rgb := bars1;
          elsif ready1 = '0' then 
            rgb := x"F0F"; 
            underflow_r <= '1';
          elsif hit1 = '1' then 
            rgb := x"0F0";
          -- Pmod VGA has four bits per channel so we keep the most significant R5/G6/B5 bits: R[15:12], G[10:7], B[4:1].
          else 
            rgb := ram_q(15 downto 12) & ram_q(10 downto 7) & ram_q(4 downto 1); 
          end if;
        end if;
        -- Sync is delayed by the same pipeline as RGB, keeping the visible image and blanking boundaries aligned at the connector.
        vga_r <= rgb(11 downto 8); vga_g <= rgb(7 downto 4); vga_b <= rgb(3 downto 0);
      end if;
    end if;
  end process;
end architecture;