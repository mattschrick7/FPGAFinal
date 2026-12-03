library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_camera_capture is end entity;
architecture tb of tb_camera_capture is
  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal vsync : std_logic := '0';
  signal href : std_logic := '0';
  signal din : std_logic_vector(7 downto 0) := (others => '0');
  signal pixel : std_logic_vector(15 downto 0);
  signal valid : std_logic;
  signal x,y : unsigned(7 downto 0);
  signal done, error : std_logic;
  signal seen : natural := 0;
begin
  clk <= not clk after 10 ns;
  dut : entity work.camera_capture
    generic map (FRAME_WIDTH => 2, FRAME_HEIGHT => 2)
    port map (pclk=>clk, rst=>rst, cam_vsync=>vsync, cam_href=>href,
      cam_data=>din, pixel_data=>pixel, pixel_valid=>valid,
      pixel_x=>x, pixel_y=>y, frame_done=>done, frame_error=>error);
  checker : process(clk)
  begin
    if rising_edge(clk) then
      if valid = '1' then
        case seen is
          when 0 => assert pixel = x"F800" and x = 0 and y = 0 severity failure;
          when 1 => assert pixel = x"07E0" and x = 1 and y = 0 severity failure;
          when 2 => assert pixel = x"001F" and x = 0 and y = 1 severity failure;
          when 3 => assert pixel = x"FFFF" and x = 1 and y = 1 severity failure;
          when others => assert false report "Unexpected pixel" severity failure;
        end case;
        seen <= seen + 1;
      end if;
    end if;
  end process;
  stim : process
    procedure send_byte(constant d : in std_logic_vector(7 downto 0)) is
    begin
      wait until falling_edge(clk);
      din <= d;
      wait until rising_edge(clk);
    end procedure;
  begin
    wait for 50 ns;
    wait until falling_edge(clk);
    rst <= '0';
    vsync <= '1';
    wait until falling_edge(clk);
    vsync <= '0';
    href <= '1';
    din <= x"F8";
    wait until rising_edge(clk);
    send_byte(x"00");
    send_byte(x"07"); send_byte(x"E0");
    wait until falling_edge(clk);
    href <= '0';
    wait for 60 ns;
    wait until falling_edge(clk);
    href <= '1';
    din <= x"00";
    wait until rising_edge(clk);
    send_byte(x"1F");
    send_byte(x"FF"); send_byte(x"FF");
    wait until falling_edge(clk);
    href <= '0';
    wait for 60 ns;
    wait until falling_edge(clk);
    vsync <= '1';
    wait for 60 ns;
    assert seen = 4 report "Expected 4 pixels" severity failure;
    assert error = '0' report "Capture flagged frame error" severity failure;
    report "PASS: 4 RGB565 pixels decoded at correct coordinates" severity note;
    wait;
  end process;
end architecture;
