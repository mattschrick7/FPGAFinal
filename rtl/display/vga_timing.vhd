-- 640x480 @ 60 Hz timing, advanced by a 25 MHz pixel enable (clk/4).
-- Using a clock enable instead of a separate 25 MHz clock keeps the whole
-- display in the system clock domain (no CDC to the SRAM).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity vga_timing is
  port (
    clk    : in  std_logic;
    rst    : in  std_logic;
    pix_en : in  std_logic;
    hcount : out unsigned(9 downto 0);   -- 0..799
    vcount : out unsigned(9 downto 0);   -- 0..524
    active : out std_logic;
    hsync  : out std_logic;              -- active low
    vsync  : out std_logic;              -- active low
    frame_start : out std_logic          -- pulse (with pix_en) at h=0, v=0
  );
end entity;

architecture rtl of vga_timing is
  constant H_VIS : natural := 640; constant H_FP : natural := 16;
  constant H_SY  : natural := 96;  constant H_TOT : natural := 800;
  constant V_VIS : natural := 480; constant V_FP : natural := 10;
  constant V_SY  : natural := 2;   constant V_TOT : natural := 525;
  signal h, v : unsigned(9 downto 0) := (others => '0');
begin
  process(clk)
  begin
    if rising_edge(clk) then
      if rst = '1' then
        h <= (others => '0');
        v <= (others => '0');
      elsif pix_en = '1' then
        if h = H_TOT-1 then
          h <= (others => '0');
          if v = V_TOT-1 then
            v <= (others => '0');
          else
            v <= v + 1;
          end if;
        else
          h <= h + 1;
        end if;
      end if;
    end if;
  end process;

  hcount <= h;
  vcount <= v;
  active <= '1' when h < H_VIS and v < V_VIS else '0';
  hsync  <= '0' when h >= H_VIS + H_FP and h < H_VIS + H_FP + H_SY else '1';
  vsync  <= '0' when v >= V_VIS + V_FP and v < V_VIS + V_FP + V_SY else '1';
  frame_start <= '1' when h = 0 and v = 0 and pix_en = '1' else '0';
end architecture;
