library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- 8N1 UART TX, 12 MHz / 104 = 115384.6 baud, +0.16% vs 115200.
entity uart_tx is
  port (clk : in std_logic; rst : in std_logic;
        start : in std_logic; data : in std_logic_vector(7 downto 0);
        tx : out std_logic; busy : out std_logic; done : out std_logic);
end entity;
architecture rtl of uart_tx is
  constant CLKS_PER_BIT : positive := 104;
  signal ticks : natural range 0 to CLKS_PER_BIT-1 := 0;
  signal bits : natural range 0 to 9 := 0;
  signal shift : std_logic_vector(9 downto 0) := (others=>'1');
  signal active : std_logic := '0';
  signal tx_r : std_logic := '1';
  signal done_r : std_logic := '0';
begin
  tx <= tx_r; busy <= active; done <= done_r;
  process(clk)
  begin
    if rising_edge(clk) then
      done_r <= '0';
      if rst='1' then
        ticks<=0; bits<=0; shift<=(others=>'1');
        active<='0'; tx_r<='1';
      elsif active='0' then
        tx_r<='1';
        if start='1' then
          shift <= '1' & data & '0';
          ticks<=0; bits<=0; active<='1'; tx_r<='0';
        end if;
      elsif ticks=CLKS_PER_BIT-1 then
        ticks<=0;
        if bits=9 then
          bits<=0; active<='0'; tx_r<='1'; done_r<='1';
        else
          bits<=bits+1;
          tx_r<=shift(bits+1);
        end if;
      else
        ticks<=ticks+1;
      end if;
    end if;
  end process;
end architecture;
