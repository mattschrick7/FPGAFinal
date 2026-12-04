-- Face detection on the Cmod A7-35T: OV7670 camera -> SRAM frame buffers ->
-- VGA (Pmod VGA), with YuNet boxes drawn over the live video.
--
--   btn0 : reset
--   btn1 : toggle picture mode (freeze the frame; boxes stay on the still)
--   led0 : camera configured        led1 : face detected (held >= 0.5 s)
--   RGB  : green = video mode, blue = picture mode, red = camera FIFO overflow
--   UART : 921600 8N1 debug port (python/uart_viewer.py)
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library unisim;
use unisim.vcomponents.all;
use work.fpga_pkg.all;

entity top is
  generic (
    -- true: Tyson's NN (rtl/tyson, activations in on-chip BRAM)
    -- false: the SRAM-based YuNet engine (rtl/nn, bit-exact with python/yunet_model.py)
    USE_TYSON_NN : boolean := true;
    CAM_DELAY_MS : natural := 10;
    CAM_SCCB_HZ  : natural := 100_000;
    UART_BAUD    : natural := 921_600
  );
  port (
    sysclk   : in  std_logic;                       -- 12 MHz
    btn      : in  std_logic_vector(1 downto 0);
    led      : out std_logic_vector(1 downto 0);
    led0_r, led0_g, led0_b : out std_logic;         -- active low
    uart_rxd_out : out std_logic;                   -- FPGA -> PC
    uart_txd_in  : in  std_logic;                   -- PC -> FPGA
    -- SRAM
    MemAdr : out   std_logic_vector(18 downto 0);
    MemDB  : inout std_logic_vector(7 downto 0);
    RamOEn, RamWEn, RamCEn : out std_logic;
    -- Pmod VGA
    vga_r, vga_g, vga_b : out std_logic_vector(3 downto 0);
    vga_hs, vga_vs : out std_logic;
    -- OV7670
    cam_pclk  : in    std_logic;
    cam_xclk  : out   std_logic;
    cam_vsync : in    std_logic;
    cam_href  : in    std_logic;
    cam_d     : in    std_logic_vector(7 downto 0);
    cam_sioc  : out   std_logic;
    cam_siod  : inout std_logic;
    cam_reset : out   std_logic;                    -- active low
    cam_pwdn  : out   std_logic
  );
end entity;

architecture rtl of top is
  signal clk, clk24, locked : std_logic;
  signal rst_req, rst : std_logic;

  signal pic_rise : std_logic;
  signal picture : std_logic := '0';
  signal heartbeat : std_logic := '0';

  -- camera
  signal cam_ok, cam_ovf, s_valid, s_sof, s_ready, siod_low : std_logic;
  signal s_data : byte_t;
  signal cam_done : std_logic;

  -- frame buffers
  signal cam_buf, disp_buf, vga_buf, nn_buf, dbg_buf : natural range 0 to 2;
  signal have_frame, nn_lock, dbg_lock : std_logic;

  -- SRAM arbiter ports
  signal p_req, p_we, p_ack : std_logic_vector(NUM_SRAM_PORTS-1 downto 0);
  signal p_addr : sram_addr_array_t(0 to NUM_SRAM_PORTS-1);
  signal p_wdata : byte_array_t(0 to NUM_SRAM_PORTS-1);
  signal rdata : byte_t;
  signal dq_o, dq_i : byte_t;
  signal dq_oe : std_logic;

  -- detections
  signal boxes : box_array_t;
  signal nboxes : natural range 0 to MAX_BOXES;
  signal boxes_upd, nn_busy : std_logic;
  signal last_cycles : unsigned(31 downto 0);
  signal status : std_logic_vector(7 downto 0);

  -- face LED: on while the latest inference has a box, and held on for
  -- FACE_HOLD cycles after the last face so a single hit is visible
  constant FACE_HOLD : natural := SYS_CLK_HZ / 2;   -- 0.5 s
  signal face_cnt : natural range 0 to FACE_HOLD := 0;
  signal face_led : std_logic := '0';
begin
  ---------------------------------------------------------------------------
  -- clocks and reset
  ---------------------------------------------------------------------------
  u_clk : entity work.clk_gen port map (clk12 => sysclk, clk100 => clk, clk24 => clk24, locked => locked);

  rst_req <= btn(0) or not locked;
  u_rst : entity work.sync_ff generic map (STAGES => 3, INIT => '1')
    port map (clk => clk, d => rst_req, q => rst);

  -- forward the 24 MHz camera clock through an ODDR
  u_xclk : ODDR
    generic map (DDR_CLK_EDGE => "OPPOSITE_EDGE", INIT => '0', SRTYPE => "SYNC")
    port map (Q => cam_xclk, C => clk24, CE => '1', D1 => '1', D2 => '0', R => '0', S => '0');

  ---------------------------------------------------------------------------
  -- picture mode button
  ---------------------------------------------------------------------------
  u_btn1 : entity work.debounce port map (clk => clk, btn => btn(1), level => open, rise => pic_rise);
  process(clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        picture <= '0';
        heartbeat <= '0';
      else
        if pic_rise = '1' then picture <= not picture; end if;
        if boxes_upd = '1' then heartbeat <= not heartbeat; end if;
      end if;
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- camera
  ---------------------------------------------------------------------------
  u_cam : entity work.camera_top
    generic map (SCCB_HZ => CAM_SCCB_HZ, DELAY_MS => CAM_DELAY_MS)
    port map (
      clk => clk, rst => rst, init_done => cam_ok, overflow => cam_ovf,
      s_valid => s_valid, s_sof => s_sof, s_data => s_data, s_ready => s_ready,
      cam_pclk => cam_pclk, cam_vsync => cam_vsync, cam_href => cam_href, cam_d => cam_d,
      cam_sioc => cam_sioc, cam_siod_low => siod_low,
      cam_reset_n => cam_reset, cam_pwdn => cam_pwdn);
  cam_siod <= '0' when siod_low = '1' else 'Z';

  u_camw : entity work.cam_writer
    port map (
      clk => clk, rst => rst, enable => cam_ok,
      s_valid => s_valid, s_sof => s_sof, s_data => s_data, s_ready => s_ready,
      buf => cam_buf, frame_done => cam_done,
      m_req => p_req(PORT_CAM), m_addr => p_addr(PORT_CAM),
      m_wdata => p_wdata(PORT_CAM), m_ack => p_ack(PORT_CAM));
  p_we(PORT_CAM) <= '1';

  u_fbm : entity work.frame_buffer_mgr
    port map (
      clk => clk, rst => rst, picture => picture, cam_done => cam_done,
      cam_buf => cam_buf, disp_buf => disp_buf, have_frame => have_frame,
      vga_buf => vga_buf, nn_lock => nn_lock, nn_buf => nn_buf,
      dbg_lock => dbg_lock, dbg_buf => dbg_buf, dropped => open);

  ---------------------------------------------------------------------------
  -- SRAM
  ---------------------------------------------------------------------------
  u_sram : entity work.sram_ctrl
    port map (
      clk => clk, rst => rst,
      p_req => p_req, p_we => p_we, p_addr => p_addr, p_wdata => p_wdata,
      p_ack => p_ack, rdata => rdata,
      sram_addr => MemAdr, sram_dq_o => dq_o, sram_dq_i => dq_i, sram_dq_oe => dq_oe,
      sram_ce_n => RamCEn, sram_oe_n => RamOEn, sram_we_n => RamWEn);
  MemDB <= dq_o when dq_oe = '1' else (others => 'Z');
  dq_i <= MemDB;

  ---------------------------------------------------------------------------
  -- display
  ---------------------------------------------------------------------------
  u_vga : entity work.vga_display
    port map (
      clk => clk, rst => rst, disp_buf => disp_buf, have_frame => have_frame,
      vga_buf => vga_buf, boxes => boxes,
      m_req => p_req(PORT_VGA), m_addr => p_addr(PORT_VGA),
      m_ack => p_ack(PORT_VGA), m_rdata => rdata,
      vga_r => vga_r, vga_g => vga_g, vga_b => vga_b, vga_hs => vga_hs, vga_vs => vga_vs);
  p_we(PORT_VGA) <= '0';
  p_wdata(PORT_VGA) <= (others => '0');

  ---------------------------------------------------------------------------
  -- neural network
  ---------------------------------------------------------------------------
  g_tyson : if USE_TYSON_NN generate
    u_nn : entity work.tyson_top
      port map (
        clk => clk, rst => rst, enable => cam_ok, have_frame => have_frame,
        lock => nn_lock, lock_buf => nn_buf,
        boxes => boxes, num_boxes => nboxes, boxes_upd => boxes_upd, busy => nn_busy,
        last_cycles => last_cycles,
        m_req => p_req(PORT_NN), m_we => p_we(PORT_NN), m_addr => p_addr(PORT_NN),
        m_wdata => p_wdata(PORT_NN), m_ack => p_ack(PORT_NN), m_rdata => rdata,
        dbg_wr_en => open, dbg_wr_addr => open, dbg_wr_data => open);
  end generate;

  g_yunet : if not USE_TYSON_NN generate
    u_nn : entity work.nn_top
      port map (
        clk => clk, rst => rst, enable => cam_ok, have_frame => have_frame,
        lock => nn_lock, lock_buf => nn_buf,
        boxes => boxes, num_boxes => nboxes, boxes_upd => boxes_upd, busy => nn_busy,
        last_cycles => last_cycles,
        m_req => p_req(PORT_NN), m_we => p_we(PORT_NN), m_addr => p_addr(PORT_NN),
        m_wdata => p_wdata(PORT_NN), m_ack => p_ack(PORT_NN), m_rdata => rdata,
        dbg_layer_done => open, dbg_layer => open);
  end generate;

  ---------------------------------------------------------------------------
  -- UART debug
  ---------------------------------------------------------------------------
  status <= cam_ok & cam_ovf & picture & nn_busy & "0000";
  u_dbg : entity work.debug_uart
    generic map (BAUD => UART_BAUD)
    port map (
      clk => clk, rst => rst, rx => uart_txd_in, tx => uart_rxd_out,
      lock => dbg_lock, lock_buf => dbg_buf,
      m_req => p_req(PORT_DBG), m_addr => p_addr(PORT_DBG),
      m_ack => p_ack(PORT_DBG), m_rdata => rdata,
      boxes => boxes, num_boxes => nboxes, last_cycles => last_cycles, status => status);
  p_we(PORT_DBG) <= '0';
  p_wdata(PORT_DBG) <= (others => '0');

  ---------------------------------------------------------------------------
  -- LEDs
  ---------------------------------------------------------------------------
  led(0) <= cam_ok;
  -- LED1 lights when a face is detected. Works without a VGA monitor.
  process(clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        face_cnt <= 0;
        face_led <= '0';
      elsif nboxes > 0 then
        face_cnt <= FACE_HOLD;
        face_led <= '1';
      elsif face_cnt /= 0 then
        face_cnt <= face_cnt - 1;
      else
        face_led <= '0';
      end if;
    end if;
  end process;
  led(1) <= face_led;

  led0_r <= not cam_ovf;
  led0_g <= picture;            -- active low: on in video mode
  led0_b <= not picture;        -- on in picture mode
end architecture;
