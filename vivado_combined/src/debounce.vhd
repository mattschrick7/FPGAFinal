-- Button synchronizer + debouncer. 'level' is the clean button state,
-- 'rise' pulses for one clk cycle when the button is pressed.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity debounce is
  generic (
    CLK_HZ : natural := 100_000_000;
    MS     : natural := 10
  );
  port (
    clk   : in  std_logic;
    btn   : in  std_logic;
    level : out std_logic;
    rise  : out std_logic
  );
end entity;

architecture rtl of debounce is
  constant LIMIT : natural := CLK_HZ / 1000 * MS;
  signal b_s     : std_logic;
  signal stable  : std_logic := '0';
  signal cnt     : natural range 0 to LIMIT := 0;
  signal rise_r  : std_logic := '0';
begin
  u_sync : entity work.sync_ff port map (clk => clk, d => btn, q => b_s);

  process(clk)
  begin
    if rising_edge(clk) then
      rise_r <= '0';
      if b_s = stable then
        cnt <= 0;
      elsif cnt = LIMIT then
        stable <= b_s;
        cnt <= 0;
        if b_s = '1' then
          rise_r <= '1';
        end if;
      else
        cnt <= cnt + 1;
      end if;
    end if;
  end process;
  level <= stable;
  rise  <= rise_r;
end architecture;
