-- 8N1 UART transmitter and receiver.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity uart_tx is
  generic (CLK_HZ : natural := 100_000_000; BAUD : natural := 921_600);
  port (
    clk   : in  std_logic;
    rst   : in  std_logic;
    start : in  std_logic;                 -- load 'data' when busy = '0'
    data  : in  std_logic_vector(7 downto 0);
    busy  : out std_logic;
    tx    : out std_logic
  );
end entity;

architecture rtl of uart_tx is
  constant DIV : natural := CLK_HZ / BAUD;
  signal cnt : natural range 0 to DIV-1 := 0;
  signal bitn : natural range 0 to 9 := 0;
  signal sh : std_logic_vector(9 downto 0) := (others => '1');
  signal act : std_logic := '0';
begin
  busy <= act;
  tx <= sh(0) when act = '1' else '1';
  process(clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        act <= '0';
      elsif act = '0' then
        if start = '1' then
          sh <= '1' & data & '0';
          cnt <= 0;
          bitn <= 0;
          act <= '1';
        end if;
      elsif cnt = DIV-1 then
        cnt <= 0;
        sh <= '1' & sh(9 downto 1);
        if bitn = 9 then
          act <= '0';
        else
          bitn <= bitn + 1;
        end if;
      else
        cnt <= cnt + 1;
      end if;
    end if;
  end process;
end architecture;

library ieee;
use ieee.std_logic_1164.all;

entity uart_rx is
  generic (CLK_HZ : natural := 100_000_000; BAUD : natural := 921_600);
  port (
    clk   : in  std_logic;
    rst   : in  std_logic;
    rx    : in  std_logic;
    valid : out std_logic;                 -- pulse with data
    data  : out std_logic_vector(7 downto 0)
  );
end entity;

architecture rtl of uart_rx is
  constant DIV : natural := CLK_HZ / BAUD;
  signal rx_s : std_logic;
  signal cnt : natural range 0 to DIV-1 := 0;
  signal bitn : natural range 0 to 9 := 0;
  signal sh : std_logic_vector(7 downto 0) := (others => '0');
  signal act, v_r : std_logic := '0';
begin
  u_s : entity work.sync_ff generic map (INIT => '1') port map (clk => clk, d => rx, q => rx_s);
  valid <= v_r;
  data <= sh;
  process(clk)
  begin
    if rising_edge(clk) then
      v_r <= '0';
      if rst = '1' then
        act <= '0';
      elsif act = '0' then
        if rx_s = '0' then                 -- start bit: sample at mid-bit
          act <= '1';
          cnt <= DIV / 2;
          bitn <= 0;
        end if;
      elsif cnt = DIV-1 then
        cnt <= 0;
        if bitn = 0 then
          if rx_s = '1' then act <= '0'; end if;   -- glitch, not a start bit
          bitn <= 1;
        elsif bitn <= 8 then
          sh <= rx_s & sh(7 downto 1);
          bitn <= bitn + 1;
        else
          act <= '0';
          if rx_s = '1' then v_r <= '1'; end if;   -- good stop bit
        end if;
      else
        cnt <= cnt + 1;
      end if;
    end if;
  end process;
end architecture;
