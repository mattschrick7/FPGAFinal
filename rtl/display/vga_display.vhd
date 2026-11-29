-- VGA output: 640x480 @ 60 Hz from the 160x120 RGB565 frame (4x upscale),
-- with bounding boxes drawn on top.
--
-- Two 160-pixel line buffers: while source line sy is on screen (4 VGA
-- lines) the next line is fetched from SRAM into the other buffer. The frame
-- buffer index and the box registers are latched once per frame during
-- vertical blanking, so a frame never tears.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fpga_pkg.all;

entity vga_display is
  port (
    clk        : in  std_logic;
    rst        : in  std_logic;
    disp_buf   : in  natural range 0 to 2;
    have_frame : in  std_logic;                  -- else show colour bars
    vga_buf    : out natural range 0 to 2;       -- buffer being scanned out
    boxes      : in  box_array_t;
    -- SRAM port (read only)
    m_req   : out std_logic;
    m_addr  : out sram_addr_t;
    m_ack   : in  std_logic;
    m_rdata : in  byte_t;
    -- Pmod VGA pins
    vga_r, vga_g, vga_b : out std_logic_vector(3 downto 0);
    vga_hs, vga_vs      : out std_logic
  );
end entity;

architecture rtl of vga_display is
  constant FETCH_V0 : natural := 500;          -- vblank line where line 0 is fetched

  signal div : unsigned(1 downto 0) := (others => '0');
  signal pix_en : std_logic := '0';
  signal h, v : unsigned(9 downto 0);
  signal act, hs, vs : std_logic;

  -- line buffer: address = bank & x
  type lb_t is array (0 to 511) of std_logic_vector(15 downto 0);
  signal lb : lb_t;
  signal lb_we : std_logic := '0';
  signal lb_wa, lb_ra : unsigned(8 downto 0) := (others => '0');
  signal lb_wd, lb_q : std_logic_vector(15 downto 0) := (others => '0');

  -- fetcher
  type fstate_t is (F_IDLE, F_READ);
  signal fstate : fstate_t := F_IDLE;
  signal f_go : std_logic := '0';
  signal f_line : natural range 0 to FRAME_H-1 := 0;
  signal f_bank : std_logic := '0';
  signal f_i : natural range 0 to LINE_BYTES-1 := 0;
  signal f_base : unsigned(SRAM_AW-1 downto 0) := (others => '0');
  signal f_hi : byte_t := (others => '0');
  signal req_r : std_logic := '0';
  signal addr_r : sram_addr_t := (others => '0');

  signal vbuf : natural range 0 to 2 := 0;
  signal have_l : std_logic := '0';
  signal bx : box_array_t := (others => BOX_NONE);

  -- output pipeline
  signal act1, hs1, vs1, hit1 : std_logic := '0';
  signal hs2, vs2 : std_logic := '1';
  signal bar1 : std_logic_vector(11 downto 0) := (others => '0');
  signal r_o, g_o, b_o : std_logic_vector(3 downto 0) := (others => '0');
begin
  vga_buf <= vbuf;
  m_req <= req_r;
  m_addr <= addr_r;

  -- 25 MHz pixel enable
  process(clk)
  begin
    if rising_edge(clk) then
      div <= div + 1;
      if div = 3 then pix_en <= '1'; else pix_en <= '0'; end if;
    end if;
  end process;

  u_tim : entity work.vga_timing
    port map (clk => clk, rst => rst, pix_en => pix_en, hcount => h, vcount => v,
              active => act, hsync => hs, vsync => vs, frame_start => open);

  ---------------------------------------------------------------------------
  -- fetch scheduling (once per VGA line, at h = 0)
  ---------------------------------------------------------------------------
  process(clk)
    variable sy : natural range 0 to 255;
  begin
    if rising_edge(clk) then
      f_go <= '0';
      if rst = '1' then
        vbuf <= 0;
        have_l <= '0';
      elsif pix_en = '1' and h = 0 then
        if v = FETCH_V0 then
          vbuf <= disp_buf;                     -- latch frame + boxes for next frame
          have_l <= have_frame;
          bx <= boxes;
          f_line <= 0;
          f_bank <= '0';
          f_go <= '1';
        elsif v < 480 and v(1 downto 0) = "00" then
          sy := to_integer(v(9 downto 2));
          if sy < FRAME_H-1 then
            f_line <= sy + 1;
            f_bank <= not v(2);                 -- bank of line sy+1
            f_go <= '1';
          end if;
        end if;
      end if;
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- fetcher: 320 byte reads -> 160 RGB565 words in the line buffer
  ---------------------------------------------------------------------------
  process(clk)
  begin
    if rising_edge(clk) then
      lb_we <= '0';
      if rst = '1' then
        fstate <= F_IDLE;
        req_r <= '0';
      else
        case fstate is
          when F_IDLE =>
            if f_go = '1' then
              f_base <= frame_addr(vbuf) + to_unsigned(f_line * LINE_BYTES, SRAM_AW);
              addr_r <= std_logic_vector(frame_addr(vbuf) + to_unsigned(f_line * LINE_BYTES, SRAM_AW));
              f_i <= 0;
              req_r <= '1';
              fstate <= F_READ;
            end if;
          when F_READ =>
            if m_ack = '1' then
              if f_i mod 2 = 0 then
                f_hi <= m_rdata;
              else
                lb_we <= '1';
                lb_wa <= f_bank & to_unsigned(f_i / 2, 8);
                lb_wd <= f_hi & m_rdata;
              end if;
              if f_i = LINE_BYTES-1 then
                req_r <= '0';
                fstate <= F_IDLE;
              else
                f_i <= f_i + 1;
                addr_r <= std_logic_vector(f_base + to_unsigned(f_i + 1, SRAM_AW));
              end if;
            end if;
        end case;
      end if;
    end if;
  end process;

  -- line buffer RAM (simple dual port)
  process(clk)
  begin
    if rising_edge(clk) then
      if lb_we = '1' then
        lb(to_integer(lb_wa)) <= lb_wd;
      end if;
      lb_q <= lb(to_integer(lb_ra));
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- pixel pipeline (advances on pix_en)
  ---------------------------------------------------------------------------
  process(clk)
    variable hit : std_logic;
    variable band : natural range 0 to 7;
  begin
    if rising_edge(clk) then
      if pix_en = '1' then
        -- stage 1: line buffer address, box hit test, colour bars
        lb_ra <= v(2) & h(9 downto 2);
        hit := '0';
        for i in 0 to MAX_BOXES-1 loop
          if bx(i).valid = '1' and h >= bx(i).x1 and h <= bx(i).x2 and
             v >= bx(i).y1 and v <= bx(i).y2 and
             (h <= bx(i).x1 + 1 or h + 1 >= bx(i).x2 or
              v <= bx(i).y1 + 1 or v + 1 >= bx(i).y2) then
            hit := '1';
          end if;
        end loop;
        hit1 <= hit;
        band := to_integer(h(9 downto 7)) mod 8;
        case band is
          when 0 => bar1 <= x"FFF"; when 1 => bar1 <= x"FF0";
          when 2 => bar1 <= x"0FF"; when 3 => bar1 <= x"0F0";
          when 4 => bar1 <= x"F0F"; when 5 => bar1 <= x"F00";
          when 6 => bar1 <= x"00F"; when others => bar1 <= x"000";
        end case;
        act1 <= act;
        hs1 <= hs;
        vs1 <= vs;

        -- stage 2: colour out (lb_q is ready: read 4 clk cycles ago)
        hs2 <= hs1;
        vs2 <= vs1;
        if act1 = '0' then
          r_o <= x"0"; g_o <= x"0"; b_o <= x"0";
        elsif hit1 = '1' then
          r_o <= x"0"; g_o <= x"F"; b_o <= x"0";
        elsif have_l = '0' then
          r_o <= bar1(11 downto 8); g_o <= bar1(7 downto 4); b_o <= bar1(3 downto 0);
        else
          r_o <= lb_q(15 downto 12);          -- R5 top 4 bits
          g_o <= lb_q(10 downto 7);           -- G6 top 4 bits
          b_o <= lb_q(4 downto 1);            -- B5 top 4 bits
        end if;
      end if;
    end if;
  end process;

  vga_r <= r_o; vga_g <= g_o; vga_b <= b_o;
  vga_hs <= hs2; vga_vs <= vs2;
end architecture;
