-- 12 MHz board clock -> 100 MHz system clock + 24 MHz camera XCLK.
-- VCO = 12 MHz * 50 = 600 MHz; /6 = 100 MHz; /25 = 24 MHz.
-- Uses the MMCME2_BASE primitive directly so no Clocking Wizard IP is needed.
library ieee;
use ieee.std_logic_1164.all;
library unisim;
use unisim.vcomponents.all;

entity clk_gen is
  port (
    clk12   : in  std_logic;
    clk100  : out std_logic;
    clk24   : out std_logic;
    locked  : out std_logic
  );
end entity;

architecture rtl of clk_gen is
  signal fb_out, fb_buf, c0, c1 : std_logic;
begin
  u_mmcm : MMCME2_BASE
    generic map (
      BANDWIDTH        => "OPTIMIZED",
      CLKIN1_PERIOD    => 83.333,
      DIVCLK_DIVIDE    => 1,
      CLKFBOUT_MULT_F  => 50.0,
      CLKFBOUT_PHASE   => 0.0,
      CLKOUT0_DIVIDE_F => 6.0,
      CLKOUT1_DIVIDE   => 25,
      STARTUP_WAIT     => FALSE
    )
    port map (
      CLKIN1   => clk12,
      CLKFBIN  => fb_buf,
      CLKFBOUT => fb_out,
      CLKFBOUTB => open,
      CLKOUT0  => c0,
      CLKOUT0B => open,
      CLKOUT1  => c1,
      CLKOUT1B => open,
      CLKOUT2  => open,
      CLKOUT2B => open,
      CLKOUT3  => open,
      CLKOUT3B => open,
      CLKOUT4  => open,
      CLKOUT5  => open,
      CLKOUT6  => open,
      LOCKED   => locked,
      PWRDWN   => '0',
      RST      => '0'
    );

  u_fb  : BUFG port map (I => fb_out, O => fb_buf);
  u_b0  : BUFG port map (I => c0, O => clk100);
  u_b1  : BUFG port map (I => c1, O => clk24);
end architecture;
