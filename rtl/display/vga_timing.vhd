library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity vga_timing is
  port (
    clk, rst, pix_en : in std_logic;
    hcount, vcount : out unsigned(9 downto 0);
    active, hsync, vsync, frame_start : out std_logic
  );
end entity;

architecture rtl of vga_timing is
  -- Current position in the complete scan, including invisible blanking
  -- Each line: 640 visible + 16 front porch + 96 sync + 48 back porch = 800.
  -- Each frame: 480 visible + 10 front porch + 2 sync + 33 back porch = 525.
  signal h : natural range 0 to 799 := 0;
  signal v : natural range 0 to 524 := 0;
begin
  -- Decode coordinates into visible-video and active-low sync signals
  -- hcount/vcount are internal coordinates, vga_display delays the resulting sync signals to match its RGB pipeline before driving the monitor.
  hcount <= to_unsigned(h, 10);
  vcount <= to_unsigned(v, 10);

  -- Blanking covers every coordinate outside the 640x480 visible rectangle.
  active <= '1' when h < 640 and v < 480 else '0';

  -- Horizontal sync occupies 656..751; vertical sync occupies lines 490..491.
  hsync <= '0' when h >= 656 and h < 752 else '1';
  vsync <= '0' when v >= 490 and v < 492 else '1';

  -- Gate the origin with pix_en so frame_start lasts one system clock, instead of all four clocks spent at pixel (0,0).
  frame_start <= '1' when pix_en = '1' and h = 0 and v = 0 else '0';

  -- Advance one pixel per enable; wrap horizontally, then vertically
  -- With a 25 MHz enable, line time is 32 us and frame time is 16.8 ms.
  process(clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then 
        h <= 0; 
        v <= 0;
      elsif pix_en = '1' then
        -- The counters hold steady on the other three system-clock edges.
        if h = 799 then
          -- Reached the end of the line so begin the next line, or wrap to the next frame.
          h <= 0;
          if v = 524 then 
            v <= 0; 
          else 
            v <= v + 1; 
          end if;
        else 
          h <= h + 1; 
        end if;
      end if;
    end if;
  end process;
end architecture;