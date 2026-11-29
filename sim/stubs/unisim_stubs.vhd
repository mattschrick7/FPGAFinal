-- Minimal behavioural stand-ins for the Xilinx primitives used in the design,
-- so GHDL can elaborate top.vhd. Vivado uses its real unisim library instead.
-- Compile into library "unisim" (sim/run_ghdl.sh does this).
library ieee;
use ieee.std_logic_1164.all;

package vcomponents is
  component MMCME2_BASE
    generic (
      BANDWIDTH : string := "OPTIMIZED"; CLKIN1_PERIOD : real := 0.0;
      DIVCLK_DIVIDE : integer := 1; CLKFBOUT_MULT_F : real := 5.0;
      CLKFBOUT_PHASE : real := 0.0; CLKOUT0_DIVIDE_F : real := 1.0;
      CLKOUT1_DIVIDE : integer := 1; STARTUP_WAIT : boolean := false);
    port (
      CLKIN1, CLKFBIN, PWRDWN, RST : in std_logic;
      CLKFBOUT, CLKFBOUTB, CLKOUT0, CLKOUT0B, CLKOUT1, CLKOUT1B, CLKOUT2, CLKOUT2B,
      CLKOUT3, CLKOUT3B, CLKOUT4, CLKOUT5, CLKOUT6, LOCKED : out std_logic);
  end component;
  component BUFG
    port (I : in std_logic; O : out std_logic);
  end component;
  component ODDR
    generic (DDR_CLK_EDGE : string := "OPPOSITE_EDGE"; INIT : bit := '0'; SRTYPE : string := "SYNC");
    port (Q : out std_logic; C, CE, D1, D2, R, S : in std_logic);
  end component;
end package;

library ieee;
use ieee.std_logic_1164.all;
entity MMCME2_BASE is
  generic (
    BANDWIDTH : string := "OPTIMIZED"; CLKIN1_PERIOD : real := 0.0;
    DIVCLK_DIVIDE : integer := 1; CLKFBOUT_MULT_F : real := 5.0;
    CLKFBOUT_PHASE : real := 0.0; CLKOUT0_DIVIDE_F : real := 1.0;
    CLKOUT1_DIVIDE : integer := 1; STARTUP_WAIT : boolean := false);
  port (
    CLKIN1, CLKFBIN, PWRDWN, RST : in std_logic;
    CLKFBOUT, CLKFBOUTB, CLKOUT0, CLKOUT0B, CLKOUT1, CLKOUT1B, CLKOUT2, CLKOUT2B,
    CLKOUT3, CLKOUT3B, CLKOUT4, CLKOUT5, CLKOUT6, LOCKED : out std_logic);
end entity;
architecture sim of MMCME2_BASE is
  constant VCO_NS : real := CLKIN1_PERIOD * real(DIVCLK_DIVIDE) / CLKFBOUT_MULT_F;
  constant P0 : time := VCO_NS * CLKOUT0_DIVIDE_F * 1 ns;
  constant P1 : time := VCO_NS * real(CLKOUT1_DIVIDE) * 1 ns;
  signal c0, c1, lk : std_logic := '0';
begin
  c0 <= not c0 after P0 / 2;
  c1 <= not c1 after P1 / 2;
  lk <= '1' after 1 us;
  CLKOUT0 <= c0; CLKOUT1 <= c1; LOCKED <= lk; CLKFBOUT <= CLKIN1;
  CLKFBOUTB <= '0'; CLKOUT0B <= '0'; CLKOUT1B <= '0'; CLKOUT2 <= '0'; CLKOUT2B <= '0';
  CLKOUT3 <= '0'; CLKOUT3B <= '0'; CLKOUT4 <= '0'; CLKOUT5 <= '0'; CLKOUT6 <= '0';
end architecture;

library ieee;
use ieee.std_logic_1164.all;
entity BUFG is port (I : in std_logic; O : out std_logic); end entity;
architecture sim of BUFG is begin O <= I; end architecture;

library ieee;
use ieee.std_logic_1164.all;
entity ODDR is
  generic (DDR_CLK_EDGE : string := "OPPOSITE_EDGE"; INIT : bit := '0'; SRTYPE : string := "SYNC");
  port (Q : out std_logic; C, CE, D1, D2, R, S : in std_logic);
end entity;
architecture sim of ODDR is begin Q <= D1 when C = '1' else D2; end architecture;
