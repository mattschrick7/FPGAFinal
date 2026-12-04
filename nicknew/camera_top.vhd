library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Standalone board top for Cmod A7 35T and OV7670.
-- Camera DVP frame -> 160x120 RGB565 dual-clock BRAM -> USB serial 115200 8N1.
-- USB UART continually sends "OV76" + 160 (LE16) + 120 (LE16) + 38400 raw bytes.
-- Clock Wizard IP must be named clk_wiz_camera, with 12MHz input, 24MHz output,
-- active-high reset, locked output. Pin assignments: constraints/camera_pins.xdc.
entity camera_top is
  port (
    clk_sys : in std_logic;  -- on-board 12MHz L17
    rst_sys : in std_logic;  -- BTN0 A18, active high
    xclk_out : out std_logic;
    cam_pclk : in std_logic;
    cam_href : in std_logic;
    cam_vsync : in std_logic;
    cam_data : in std_logic_vector(7 downto 0);
    cam_sioc : inout std_logic; -- open drain SCCB clock
    cam_siod : inout std_logic; -- open drain SCCB data
    cam_reset_n : out std_logic;
    cam_pwdn : out std_logic;
    uart_tx_out : out std_logic; -- to on-board USB UART J18
    led_init : out std_logic; -- LED0 A17
    led_frame : out std_logic  -- LED1 C16
  );
end entity;
architecture rtl of camera_top is
  component clk_wiz_camera is
    port (clk_out1:out std_logic; reset:in std_logic;
          locked:out std_logic; clk_in1:in std_logic);
  end component;
  signal clk_cam : std_logic;
  signal locked : std_logic;
  signal rst_req : std_logic;
  signal capture_rst_1 : std_logic := '1';
  signal capture_rst_2 : std_logic := '1';
  signal boot_count : integer range 0 to 240000 := 0;
  signal boot_ready : std_logic := '0';
  signal init_start : std_logic := '0';
  signal init_issued : std_logic := '0';
  signal init_done : std_logic;
  signal init_ok : std_logic := '0';
  signal init_p1, init_p2 : std_logic := '0';
  -- Diagnostic: PCLK-edge presence and VSYNC activity (sticky until reset).
  signal pclk_div : unsigned(11 downto 0) := (others=>'0');
  signal pclk_marker : std_logic := '0';
  signal marker_sync1, marker_sync2 : std_logic := '0';
  signal marker_last, pclk_seen : std_logic := '0';
  signal vs_sync1, vs_sync2, vs_seen : std_logic := '0';
  signal px_data : std_logic_vector(15 downto 0);
  signal px_valid : std_logic;
  signal px_x, px_y : unsigned(7 downto 0);
  signal frame_done, frame_error : std_logic;
  type ram_t is array (0 to 19199) of std_logic_vector(15 downto 0);
  signal ram : ram_t;
  attribute ram_style : string;
  attribute ram_style of ram : signal is "block";
  signal read_addr : integer range 0 to 19199 := 0;
  signal read_data : std_logic_vector(15 downto 0);
  signal px_count : integer range 0 to 19200 := 0;
  signal frozen : std_logic := '0';
  signal ready_sync1, ready_sync2 : std_logic := '0';
  signal release_sys : std_logic := '0';
  signal release_p1, release_p2 : std_logic := '0';
  signal tx_start : std_logic := '0';
  signal tx_byte : std_logic_vector(7 downto 0) := (others=>'0');
  signal tx_done : std_logic;
  type send_state_t is (WAIT_FRAME, HEADER, HEADER_WAIT, FETCH, FETCH_WAIT, FETCH_LATCH,
                        SEND_HIGH, HIGH_WAIT, SEND_LOW, LOW_WAIT,
                        RELEASE_FRAME, WAIT_UNREADY);
  signal send_state : send_state_t := WAIT_FRAME;
  signal header_index : integer range 0 to 7 := 0;
  signal pixel_index : integer range 0 to 19199 := 0;
  signal saved_pixel : std_logic_vector(15 downto 0);
  function header_byte(i:integer) return std_logic_vector is
  begin
    case i is
      when 0 => return x"4F"; -- O
      when 1 => return x"56"; -- V
      when 2 => return x"37"; -- 7
      when 3 => return x"36"; -- 6
      when 4 => return x"A0"; -- 160 little endian
      when 5 => return x"00";
      when 6 => return x"78"; -- 120 little endian
      when others => return x"00";
    end case;
  end function;
begin
  u_clock : clk_wiz_camera port map
    (clk_in1=>clk_sys, reset=>rst_sys, clk_out1=>clk_cam, locked=>locked);
  xclk_out <= clk_cam;
  rst_req <= rst_sys or not locked;
  cam_pwdn <= '0';
  cam_reset_n <= boot_ready;
  -- DIAGNOSTIC LED MEANINGS (different from normal camera build):
  -- LD1: at least ~4096 camera PCLK cycles have reached FPGA
  -- LD2: camera VSYNC has been seen high
  led_init <= locked;
  led_frame <= boot_ready;

  process(cam_pclk, rst_req)
  begin
    if rst_req='1' then
      pclk_div <= (others=>'0');
      pclk_marker <= '0';
    elsif rising_edge(cam_pclk) then
      if pclk_div = to_unsigned(4095,pclk_div'length) then
        pclk_div <= (others=>'0');
        pclk_marker <= not pclk_marker;
      else
        pclk_div <= pclk_div + 1;
      end if;
    end if;
  end process;

  process(clk_sys)
  begin
    if rising_edge(clk_sys) then
      if rst_req='1' then
        marker_sync1 <= '0'; marker_sync2 <= '0'; marker_last <= '0';
        pclk_seen <= '0'; vs_sync1 <= '0'; vs_sync2 <= '0'; vs_seen <= '0';
      else
        marker_sync1 <= pclk_marker;
        marker_sync2 <= marker_sync1;
        marker_last <= marker_sync2;
        if marker_sync2 /= marker_last then pclk_seen <= '1'; end if;
        vs_sync1 <= cam_vsync;
        vs_sync2 <= vs_sync1;
        if vs_sync2='1' then vs_seen <= '1'; end if;
      end if;
    end if;
  end process;

  -- 20ms after PLL lock before releasing camera hardware reset.
  process(clk_sys)
  begin
    if rising_edge(clk_sys) then
      if rst_req='1' then
        boot_count<=0; boot_ready<='0';
      elsif boot_count=240000 then
        boot_ready<='1';
      else boot_count<=boot_count+1;
      end if;
    end if;
  end process;

  u_init : entity work.camera_init generic map (CLK_HZ=>12000000)
    port map (clk=>clk_sys, rst=>rst_req, start=>init_start,
              sioc=>cam_sioc, siod=>cam_siod,
              busy=>open, done=>init_done);
  process(clk_sys)
  begin
    if rising_edge(clk_sys) then
      init_start<='0';
      if rst_req='1' then init_issued<='0'; init_ok<='0';
      elsif boot_ready='1' and init_issued='0' then
        init_issued<='1'; init_start<='1';
      elsif init_done='1' then init_ok<='1';
      end if;
    end if;
  end process;

  -- Camera capture reset deasserts only on valid PCLK edges.
  process(cam_pclk,rst_req)
  begin
    if rst_req='1' then capture_rst_1<='1'; capture_rst_2<='1';
    elsif rising_edge(cam_pclk) then
      capture_rst_1<='0'; capture_rst_2<=capture_rst_1;
    end if;
  end process;
  u_capture : entity work.camera_capture
    port map (pclk=>cam_pclk, rst=>capture_rst_2,
      cam_vsync=>cam_vsync, cam_href=>cam_href, cam_data=>cam_data,
      pixel_data=>px_data, pixel_valid=>px_valid,
      pixel_x=>px_x, pixel_y=>px_y,
      frame_done=>frame_done, frame_error=>frame_error);

  -- PCLK domain: write a complete frame to BRAM, then freeze writes.
  -- 4-phase ready/release handshake across the clock domains.
  process(cam_pclk)
    variable addr : integer;
  begin
    if rising_edge(cam_pclk) then
      release_p1<=release_sys; release_p2<=release_p1;
      init_p1<=init_ok; init_p2<=init_p1;
      if capture_rst_2='1' then
        frozen<='0'; px_count<=0;
        release_p1<='0'; release_p2<='0';
        init_p1<='0'; init_p2<='0';
      elsif release_p2='1' then
        frozen<='0'; px_count<=0;
      elsif frozen='0' and init_p2='1' then
        if frame_done='1' then
          if px_count=19200 and frame_error='0' then
            frozen<='1';
          end if;
          px_count<=0;
        elsif px_valid='1' then
          addr:=to_integer(px_y)*160+to_integer(px_x);
          if addr>=0 and addr<19200 then
            ram(addr)<=px_data;
            if px_count<19200 then px_count<=px_count+1; end if;
          end if;
        end if;
      end if;
    end if;
  end process;

  -- Separate, clocked BRAM read port (true dual-clock block RAM).
  process(clk_sys)
  begin
    if rising_edge(clk_sys) then
      read_data<=ram(read_addr);
    end if;
  end process;

  u_uart : entity work.uart_tx
    port map (clk=>clk_sys, rst=>rst_req,
      start=>tx_start, data=>tx_byte, tx=>uart_tx_out,
      busy=>open, done=>tx_done);

  process(clk_sys)
  begin
    if rising_edge(clk_sys) then
      ready_sync1<=frozen; ready_sync2<=ready_sync1;
      tx_start<='0';
      if rst_req='1' then
        ready_sync1<='0'; ready_sync2<='0';
        release_sys<='0'; send_state<=WAIT_FRAME;
        read_addr<=0; pixel_index<=0; header_index<=0;
        saved_pixel<=(others=>'0'); tx_byte<=(others=>'0');
      else
        case send_state is
          when WAIT_FRAME =>
            if ready_sync2='1' then
              header_index<=0; send_state<=HEADER;
            end if;
          when HEADER =>
            tx_byte<=header_byte(header_index); tx_start<='1';
            send_state<=HEADER_WAIT;
          when HEADER_WAIT =>
            if tx_done='1' then
              if header_index=7 then
                read_addr<=0; pixel_index<=0; send_state<=FETCH;
              else header_index<=header_index+1; send_state<=HEADER; end if;
            end if;
          when FETCH =>
            read_addr<=pixel_index;
            send_state<=FETCH_WAIT;
          when FETCH_WAIT =>
            -- BRAM read port sees newly assigned read_addr on this edge.
            send_state<=FETCH_LATCH;
          when FETCH_LATCH =>
            saved_pixel<=read_data;
            send_state<=SEND_HIGH;
          when SEND_HIGH =>
            tx_byte<=saved_pixel(15 downto 8); tx_start<='1';
            send_state<=HIGH_WAIT;
          when HIGH_WAIT =>
            if tx_done='1' then send_state<=SEND_LOW; end if;
          when SEND_LOW =>
            tx_byte<=saved_pixel(7 downto 0); tx_start<='1';
            send_state<=LOW_WAIT;
          when LOW_WAIT =>
            if tx_done='1' then
              if pixel_index=19199 then send_state<=RELEASE_FRAME;
              else pixel_index<=pixel_index+1; send_state<=FETCH; end if;
            end if;
          when RELEASE_FRAME =>
            release_sys<='1'; send_state<=WAIT_UNREADY;
          when WAIT_UNREADY =>
            if ready_sync2='0' then
              release_sys<='0'; send_state<=WAIT_FRAME;
            end if;
        end case;
      end if;
    end if;
  end process;
end architecture;
