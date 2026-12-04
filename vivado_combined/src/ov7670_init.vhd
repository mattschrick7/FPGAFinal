-- Programs the OV7670 over SCCB at startup: QQVGA (160x120) RGB565.
--
-- The register list is a starting point built from the Linux ov7670 driver
-- (QQVGA window + scaler) and the widely used FPGA RGB565 setup. Image
-- quality (colour matrix, gamma, AWB) is worth tuning with the UART frame
-- dump: edit REGS below and rebuild.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ov7670_init is
  generic (
    CLK_HZ   : natural := 100_000_000;
    SCCB_HZ  : natural := 100_000;
    DELAY_MS : natural := 10          -- wait after power-up and after soft reset
  );
  port (
    clk      : in  std_logic;
    rst      : in  std_logic;
    start    : in  std_logic;
    busy     : out std_logic;
    done     : out std_logic;         -- one-cycle pulse when the whole table is written
    sioc     : out std_logic;
    siod_low : out std_logic
  );
end entity;

architecture rtl of ov7670_init is
  -- x"RRVV" = write VV to register RR.  x"FFF0" = delay, x"FFFF" = end.
  type rom_t is array (natural range <>) of std_logic_vector(15 downto 0);
  constant REGS : rom_t := (
    x"1280",            -- COM7: soft reset
    x"FFF0",            -- wait
    x"1204",            -- COM7: RGB output
    x"1100",            -- CLKRC: internal clock = XCLK (24 MHz -> 30 fps)
    x"0C04",            -- COM3: DCW (down-sampling) enable
    x"3E1A",            -- COM14: manual scaling, PCLK divide by 4
    x"703A",            -- SCALING_XSC (default; bit 7 = test pattern off)
    x"7135",            -- SCALING_YSC (default)
    x"7222",            -- SCALING_DCWCTR: down-sample by 4 in both directions
    x"73F2",            -- SCALING_PCLK_DIV: divide by 4
    x"A202",            -- SCALING_PCLK_DELAY
    x"40D0",            -- COM15: RGB565, full 0..255 range
    x"8C00",            -- RGB444 off
    x"0400",            -- COM1
    x"3A04",            -- TSLB: output sequence (YUYV/RGB byte order)
    x"1438",            -- COM9: AGC gain ceiling 4x
    -- QQVGA window (Linux driver: hstart 174, hstop 30, vstart 12, vstop 492)
    x"1715", x"1803", x"32B6", x"1903", x"1A7B", x"0300",
    -- colour matrix
    x"4FB3", x"50B3", x"5100", x"523D", x"53A7", x"54E4", x"589E",
    x"3DC0",            -- COM13: gamma + UV saturation auto adjust
    x"0F41", x"1E00", x"330B", x"3C78", x"6900", x"7400", x"B084", x"B10C",
    x"B20E", x"B380",
    -- gamma curve
    x"7A20", x"7B10", x"7C1E", x"7D35", x"7E5A", x"7F69", x"8076", x"8180",
    x"8288", x"838F", x"8496", x"85A3", x"86AF", x"87C4", x"88D7", x"89E8",
    -- AGC / AEC / AWB
    x"13E0", x"0000", x"1000", x"0D40", x"A505", x"AB07", x"2495", x"2533",
    x"26E3", x"9F78", x"A068", x"A103", x"A6D8", x"A7D8", x"A8F0", x"A990",
    x"AA94", x"13E7",
    x"FFFF"
  );

  constant DELAY_CYC : natural := CLK_HZ / 1000 * DELAY_MS;
  type state_t is (S_IDLE, S_POWERUP, S_FETCH, S_SEND, S_WAIT, S_DELAY, S_DONE);
  signal state : state_t := S_IDLE;
  signal idx   : natural range 0 to REGS'length-1 := 0;
  signal dcnt  : natural range 0 to DELAY_CYC := 0;
  signal entry : std_logic_vector(15 downto 0);
  signal sc_start, sc_busy, sc_done : std_logic;
  signal done_r : std_logic := '0';
begin
  entry <= REGS(idx);
  busy <= '0' when state = S_IDLE or state = S_DONE else '1';
  done <= done_r;

  u_sccb : entity work.sccb_master
    generic map (CLK_HZ => CLK_HZ, SCCB_HZ => SCCB_HZ)
    port map (
      clk => clk, rst => rst, start => sc_start, busy => sc_busy, done => sc_done,
      reg_addr => entry(15 downto 8), reg_data => entry(7 downto 0),
      sioc => sioc, siod_low => siod_low);

  process(clk)
  begin
    if rising_edge(clk) then
      sc_start <= '0';
      done_r <= '0';
      if rst = '1' then
        state <= S_IDLE;
        idx <= 0;
        dcnt <= 0;
      else
        case state is
          when S_IDLE | S_DONE =>
            if start = '1' then
              idx <= 0;
              dcnt <= 0;
              state <= S_POWERUP;
            end if;
          when S_POWERUP =>
            if dcnt = DELAY_CYC then
              dcnt <= 0;
              state <= S_FETCH;
            else
              dcnt <= dcnt + 1;
            end if;
          when S_FETCH =>
            if entry = x"FFFF" then
              done_r <= '1';
              state <= S_DONE;
            elsif entry = x"FFF0" then
              dcnt <= 0;
              state <= S_DELAY;
            else
              sc_start <= '1';
              state <= S_SEND;
            end if;
          when S_SEND =>                       -- wait for the master to take it
            if sc_busy = '1' then
              state <= S_WAIT;
            end if;
          when S_WAIT =>
            if sc_done = '1' then
              idx <= idx + 1;
              state <= S_FETCH;
            end if;
          when S_DELAY =>
            if dcnt = DELAY_CYC then
              idx <= idx + 1;
              state <= S_FETCH;
            else
              dcnt <= dcnt + 1;
            end if;
        end case;
      end if;
    end if;
  end process;
end architecture;
