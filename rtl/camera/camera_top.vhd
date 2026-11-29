-- Camera subsystem: SCCB init (system clock), DVP capture (PCLK) and the
-- PCLK -> system clock FIFO. Output is a byte stream in the system domain.
library ieee;
use ieee.std_logic_1164.all;

entity camera_top is
  generic (
    CLK_HZ   : natural := 100_000_000;
    SCCB_HZ  : natural := 100_000;
    DELAY_MS : natural := 10
  );
  port (
    clk        : in  std_logic;           -- system clock
    rst        : in  std_logic;           -- system reset (sync, active high)
    init_done  : out std_logic;           -- level: camera registers written
    overflow   : out std_logic;           -- sticky: FIFO overflowed (writer too slow)
    -- byte stream (first-word-fall-through)
    s_valid    : out std_logic;
    s_sof      : out std_logic;
    s_data     : out std_logic_vector(7 downto 0);
    s_ready    : in  std_logic;           -- pop
    -- camera pins
    cam_pclk   : in  std_logic;
    cam_vsync  : in  std_logic;
    cam_href   : in  std_logic;
    cam_d      : in  std_logic_vector(7 downto 0);
    cam_sioc   : out std_logic;
    cam_siod_low : out std_logic;
    cam_reset_n: out std_logic;
    cam_pwdn   : out std_logic
  );
end entity;

architecture rtl of camera_top is
  signal prst : std_logic;
  signal cap_we : std_logic;
  signal cap_d  : std_logic_vector(8 downto 0);
  signal f_q    : std_logic_vector(8 downto 0);
  signal f_empty, f_ovf, ovf_s : std_logic;
  signal init_start, init_done_p, done_r : std_logic := '0';
  signal started : std_logic := '0';
begin
  cam_reset_n <= not rst;
  cam_pwdn    <= '0';

  -- reset into the PCLK domain
  u_prst : entity work.sync_ff generic map (STAGES => 3, INIT => '1')
    port map (clk => cam_pclk, d => rst, q => prst);

  -- start register programming once after reset
  process(clk)
  begin
    if rising_edge(clk) then
      init_start <= '0';
      if rst = '1' then
        started <= '0';
        done_r <= '0';
      else
        if started = '0' then
          started <= '1';
          init_start <= '1';
        end if;
        if init_done_p = '1' then
          done_r <= '1';
        end if;
      end if;
    end if;
  end process;
  init_done <= done_r;

  u_init : entity work.ov7670_init
    generic map (CLK_HZ => CLK_HZ, SCCB_HZ => SCCB_HZ, DELAY_MS => DELAY_MS)
    port map (clk => clk, rst => rst, start => init_start, busy => open,
              done => init_done_p, sioc => cam_sioc, siod_low => cam_siod_low);

  u_cap : entity work.dvp_capture
    port map (pclk => cam_pclk, rst => prst, vsync => cam_vsync, href => cam_href,
              d => cam_d, wr_en => cap_we, wr_data => cap_d);

  u_fifo : entity work.async_fifo
    generic map (WIDTH => 9, ABITS => 10)
    port map (
      wr_clk => cam_pclk, wr_rst => prst, wr_en => cap_we, wr_data => cap_d,
      full => open, overflow => f_ovf,
      rd_clk => clk, rd_rst => rst, rd_en => s_ready, rd_data => f_q, empty => f_empty);

  u_ovf : entity work.sync_ff port map (clk => clk, d => f_ovf, q => ovf_s);
  overflow <= ovf_s;
  s_valid <= not f_empty;
  s_sof   <= f_q(8);
  s_data  <= f_q(7 downto 0);
end architecture;
