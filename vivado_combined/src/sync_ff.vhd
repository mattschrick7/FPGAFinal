-- Two-flop synchronizer for single-bit signals crossing into clk's domain.
-- Only use it for level signals (or slow pulses); for buses use async_fifo.
library ieee;
use ieee.std_logic_1164.all;

entity sync_ff is
  generic (
    STAGES : positive := 2;
    INIT   : std_logic := '0'
  );
  port (
    clk : in  std_logic;
    d   : in  std_logic;
    q   : out std_logic
  );
end entity;

architecture rtl of sync_ff is
  signal sr : std_logic_vector(STAGES-1 downto 0) := (others => INIT);
  attribute ASYNC_REG : string;
  attribute ASYNC_REG of sr : signal is "TRUE";
begin
  process(clk)
  begin
    if rising_edge(clk) then
      sr <= sr(STAGES-2 downto 0) & d;
    end if;
  end process;
  q <= sr(STAGES-1);
end architecture;
