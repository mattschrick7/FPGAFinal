-- OV7670 DVP capture, runs in the camera PCLK domain.
-- Every PCLK rising edge with HREF high carries one byte. Each byte is pushed
-- into the CDC FIFO as {sof, byte}; sof marks the first byte after VSYNC.
library ieee;
use ieee.std_logic_1164.all;

entity dvp_capture is
  port (
    pclk    : in  std_logic;
    rst     : in  std_logic;               -- synchronous to pclk
    vsync   : in  std_logic;
    href    : in  std_logic;
    d       : in  std_logic_vector(7 downto 0);
    wr_en   : out std_logic;
    wr_data : out std_logic_vector(8 downto 0)
  );
end entity;

architecture rtl of dvp_capture is
  signal vs_r, hr_r : std_logic := '0';
  signal d_r : std_logic_vector(7 downto 0) := (others => '0');
  signal sof_pend : std_logic := '1';
  signal we : std_logic := '0';
  signal wd : std_logic_vector(8 downto 0) := (others => '0');
  attribute IOB : string;
  attribute IOB of vs_r, hr_r, d_r : signal is "TRUE";
begin
  process(pclk)
  begin
    if rising_edge(pclk) then
      vs_r <= vsync;
      hr_r <= href;
      d_r  <= d;
      we <= '0';
      if rst = '1' then
        sof_pend <= '1';
      elsif vs_r = '1' then
        sof_pend <= '1';                    -- vertical blanking: next byte starts a frame
      elsif hr_r = '1' then
        we <= '1';
        wd <= sof_pend & d_r;
        sof_pend <= '0';
      end if;
    end if;
  end process;
  wr_en <= we;
  wr_data <= wd;
end architecture;
