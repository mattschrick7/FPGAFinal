library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
entity tb_camera_downsample is end entity;
architecture tb of tb_camera_downsample is
  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal din : std_logic_vector(15 downto 0) := x"F800";
  signal valid_in : std_logic := '0';
  signal xin, yin : unsigned(7 downto 0) := (others => '0');
  signal dout : std_logic_vector(23 downto 0);
  signal xout, yout : unsigned(6 downto 0);
  signal valid_out : std_logic;
  signal count : natural := 0;
begin
  clk <= not clk after 5 ns;
  dut : entity work.camera_downsample
    port map (clk=>clk,rst=>rst,pixel_in=>din,valid_in=>valid_in,
      x_in=>xin,y_in=>yin,pixel_bgr=>dout,x_out=>xout,y_out=>yout,
      valid_out=>valid_out);
  process(clk)
  begin
    if rising_edge(clk) and valid_out='1' then
      assert dout = x"0000FF" report "BGR red conversion failed" severity failure;
      assert to_integer(xout)<128 and to_integer(yout)<96 severity failure;
      count <= count+1;
    end if;
  end process;
  process
  begin
    wait until falling_edge(clk);
    rst <= '0';
    for yy in 0 to 119 loop
      for xx in 0 to 159 loop
        wait until falling_edge(clk);
        valid_in <= '1';
        xin <= to_unsigned(xx,8);
        yin <= to_unsigned(yy,8);
      end loop;
    end loop;
    wait until falling_edge(clk);
    valid_in <= '0';
    wait for 40 ns;
    assert count = 128*96 report "Wrong output pixel count" severity failure;
    report "PASS: 128x96 BGR pixels produced" severity note;
    wait;
  end process;
end architecture;
