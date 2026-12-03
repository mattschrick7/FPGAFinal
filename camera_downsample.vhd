library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Simple streaming 160x120 -> 128x96: drop every fifth row and column.
-- Convert RGB565 into 8-bit BGR channels (output order B,G,R).
-- Latency: 1 pclk cycle; input pixels may be continuous.
entity camera_downsample is
  port (
    clk         : in  std_logic;
    rst         : in  std_logic;
    pixel_in    : in  std_logic_vector(15 downto 0);
    valid_in    : in  std_logic;
    x_in        : in  unsigned(7 downto 0);
    y_in        : in  unsigned(7 downto 0);
    pixel_bgr   : out std_logic_vector(23 downto 0);
    x_out       : out unsigned(6 downto 0);
    y_out       : out unsigned(6 downto 0);
    valid_out   : out std_logic
  );
end entity;
architecture rtl of camera_downsample is
begin
  process(clk)
    variable r5, b5 : std_logic_vector(4 downto 0);
    variable g6 : std_logic_vector(5 downto 0);
  begin
    if rising_edge(clk) then
      valid_out <= '0';
      if rst = '1' then
        pixel_bgr <= (others => '0');
        x_out <= (others => '0');
        y_out <= (others => '0');
      elsif valid_in = '1' then
        if (to_integer(x_in) mod 5 /= 4) and (to_integer(y_in) mod 5 /= 4) then
          r5 := pixel_in(15 downto 11);
          g6 := pixel_in(10 downto 5);
          b5 := pixel_in(4 downto 0);
          pixel_bgr <= b5 & b5(4 downto 2) &
                       g6 & g6(5 downto 4) &
                       r5 & r5(4 downto 2);
          x_out <= to_unsigned(to_integer(x_in) - (to_integer(x_in) / 5), 7);
          y_out <= to_unsigned(to_integer(y_in) - (to_integer(y_in) / 5), 7);
          valid_out <= '1';
        end if;
      end if;
    end if;
  end process;
end architecture;
