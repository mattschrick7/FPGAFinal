-- Simple OV7670 DVP model: streams a 160x120 RGB565 frame from a hex file
-- forever. VSYNC high during vertical blanking, HREF high for 320 bytes per
-- line, data changes on the falling edge of PCLK.
library ieee;
use ieee.std_logic_1164.all;
use std.textio.all;

entity ov7670_model is
  generic (
    FRAME_FILE : string;
    PCLK_PERIOD : time := 40 ns;
    H_BLANK : natural := 80;            -- PCLKs between lines
    V_BLANK_LINES : natural := 3
  );
  port (
    enable : in  std_logic;
    pclk   : out std_logic;
    vsync  : out std_logic;
    href   : out std_logic;
    d      : out std_logic_vector(7 downto 0);
    frames : out natural
  );
end entity;

architecture sim of ov7670_model is
  type frame_t is array (0 to 38399) of std_logic_vector(7 downto 0);
  signal clk : std_logic := '0';

  impure function load return frame_t is
    file f : text open read_mode is FRAME_FILE;
    variable l : line;
    variable v : std_logic_vector(7 downto 0);
    variable m : frame_t;
  begin
    for i in m'range loop
      readline(f, l);
      hread(l, v);
      m(i) := v;
    end loop;
    return m;
  end function;
  constant FRAME : frame_t := load;
begin
  clk <= not clk after PCLK_PERIOD / 2;
  pclk <= clk;

  process
    variable n : natural := 0;
  begin
    vsync <= '0'; href <= '0'; d <= (others => '0');
    frames <= 0;
    wait until enable = '1';
    loop
      wait until falling_edge(clk);
      vsync <= '1';
      for i in 1 to V_BLANK_LINES * (320 + H_BLANK) loop
        wait until falling_edge(clk);
      end loop;
      vsync <= '0';
      for i in 1 to H_BLANK loop
        wait until falling_edge(clk);
      end loop;
      for y in 0 to 119 loop
        for x in 0 to 319 loop
          href <= '1';
          d <= FRAME(y * 320 + x);
          wait until falling_edge(clk);
        end loop;
        href <= '0';
        for i in 1 to H_BLANK loop
          wait until falling_edge(clk);
        end loop;
      end loop;
      n := n + 1;
      frames <= n;
    end loop;
  end process;
end architecture;
