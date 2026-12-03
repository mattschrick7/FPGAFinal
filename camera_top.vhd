library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Camera subsystem top, using Vivado Clocking Wizard IP: clk_wiz_camera.
-- Wizard settings: clk_in1=12 MHz, clk_out1=24 MHz, active-high reset,
-- enabled 'locked' output. This file is NOT a finished board-level design:
-- pixel outputs are PCLK-domain and require an async FIFO before SRAM/100 MHz.
entity camera_top is
  port (
    clk_sys       : in    std_logic; -- Cmod A7 on-board 12 MHz input
    rst_sys       : in    std_logic; -- active-high user reset
    xclk_out      : out   std_logic; -- to OV7670 XLK
    cam_pclk      : in    std_logic;
    cam_href      : in    std_logic;
    cam_vsync     : in    std_logic;
    cam_data      : in    std_logic_vector(7 downto 0);
    cam_sioc      : out   std_logic;
    cam_siod      : inout std_logic;
    pixel_data    : out   std_logic_vector(15 downto 0);
    pixel_valid   : out   std_logic;
    pixel_x       : out   unsigned(7 downto 0);
    pixel_y       : out   unsigned(7 downto 0);
    init_finished : out   std_logic;
    frame_done    : out   std_logic;
    frame_error   : out   std_logic
  );
end entity;

architecture rtl of camera_top is
  -- This declaration matches standard Clocking Wizard port naming.
  -- If Vivado generated different names, match its IP instantiation template.
  component clk_wiz_camera is
    port (
      clk_out1 : out std_logic;
      reset    : in  std_logic;
      locked   : out std_logic;
      clk_in1  : in  std_logic
    );
  end component;

  signal clk_cam      : std_logic;
  signal clock_locked : std_logic;
  signal rst_req      : std_logic;
  signal rst_s1       : std_logic := '1';
  signal rst_s2       : std_logic := '1';
  signal init_start   : std_logic := '0';
  signal init_sent    : std_logic := '0';
  signal init_done    : std_logic;
  signal init_finished_r : std_logic := '0';
begin
  u_clock : clk_wiz_camera
    port map (
      clk_in1  => clk_sys,
      reset    => rst_sys,
      clk_out1 => clk_cam,
      locked   => clock_locked
    );

  xclk_out <= clk_cam;

  -- Assertion is asynchronous; deassertion is synchronized to PCLK.
  -- Keep capture in reset until the MMCM is locked and the camera has PCLK.
  rst_req <= rst_sys or not clock_locked;
  process(cam_pclk, rst_req)
  begin
    if rst_req = '1' then
      rst_s1 <= '1';
      rst_s2 <= '1';
    elsif rising_edge(cam_pclk) then
      rst_s1 <= '0';
      rst_s2 <= rst_s1;
    end if;
  end process;

  init_finished <= init_finished_r;

  u_config : entity work.camera_init
    generic map (CLK_HZ => 12000000)
    port map (
      clk => clk_sys, rst => rst_req, start => init_start,
      sioc => cam_sioc, siod => cam_siod,
      busy => open, done => init_done
    );

  u_capture : entity work.camera_capture
    port map (
      pclk => cam_pclk, rst => rst_s2,
      cam_vsync => cam_vsync, cam_href => cam_href, cam_data => cam_data,
      pixel_data => pixel_data, pixel_valid => pixel_valid,
      pixel_x => pixel_x, pixel_y => pixel_y,
      frame_done => frame_done, frame_error => frame_error
    );

  process(clk_sys)
  begin
    if rising_edge(clk_sys) then
      init_start <= '0';
      if rst_req = '1' then
        init_sent <= '0';
        init_finished_r <= '0';
      elsif init_sent = '0' then
        init_start <= '1';
        init_sent <= '1';
      elsif init_done = '1' then
        init_finished_r <= '1';
      end if;
    end if;
  end process;
end architecture;
