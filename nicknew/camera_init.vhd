library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Example OV7670 RGB565 QQVGA initialization sequence.
-- Values are based on published OV7670 example sequences, not confirmed
-- on the user's particular breakout. Verify on hardware before integration.
entity camera_init is
  generic (CLK_HZ : positive := 12000000);
  port (
    clk       : in    std_logic;
    rst       : in    std_logic;
    start     : in    std_logic;
    sioc      : inout std_logic;
    siod      : inout std_logic;
    busy      : out   std_logic;
    done      : out   std_logic
  );
end entity;

architecture rtl of camera_init is
  type reg_list_t is array (natural range <>) of std_logic_vector(15 downto 0);
  -- address in high byte, data in low byte.
  constant REGS : reg_list_t := (
    x"1280", -- COM7: software reset
    x"1101", -- CLKRC
    x"1204", -- COM7: RGB
    x"8C00", -- RGB444 disabled
    x"40D0", -- COM15: RGB565/full range (verify against sensor rev)
    x"3A04", -- TSLB ordering
    x"3D88", -- COM13 color formatting
    x"0C04", -- COM3: enable downsampling
    x"3E1A", -- COM14: manual scaling / divided PCLK
    x"7222", -- downsample by four
    x"73F2", -- clock divider scaling
    x"1716", -- HSTART
    x"1804", -- HSTOP
    x"32A4", -- HREF
    x"1902", -- VSTART
    x"1A7A", -- VSTOP
    x"030A"  -- VREF
  );
  type state_t is (IDLE, ISSUE, WAIT_BUSY, WAIT_DONE, DELAY_RESET, FINISHED);
  signal state : state_t := IDLE;
  signal index : natural range 0 to REGS'length-1 := 0;
  signal write_start : std_logic := '0';
  signal write_busy, write_done : std_logic;
  signal done_r : std_logic := '0';
  signal delay_count : natural range 0 to CLK_HZ/100 := 0;
begin
  busy <= '0' when state = IDLE else '1';
  done <= done_r;
  u_writer : entity work.sccb_write
    generic map (CLK_HZ => CLK_HZ, BUS_HZ => 100000)
    port map (
      clk => clk, rst => rst, start => write_start,
      reg_addr => REGS(index)(15 downto 8),
      reg_value => REGS(index)(7 downto 0),
      sioc => sioc, siod => siod,
      busy => write_busy, done => write_done
    );

  process(clk)
  begin
    if rising_edge(clk) then
      write_start <= '0';
      done_r <= '0';
      if rst = '1' then
        state <= IDLE;
        index <= 0;
        delay_count <= 0;
      else
        case state is
          when IDLE =>
            if start = '1' then
              index <= 0;
              state <= ISSUE;
            end if;
          when ISSUE =>
            write_start <= '1';
            state <= WAIT_BUSY;
          when WAIT_BUSY =>
            if write_busy = '1' then
              state <= WAIT_DONE;
            end if;
          when WAIT_DONE =>
            if write_done = '1' then
              if index = 0 then
                delay_count <= 0;
                state <= DELAY_RESET;
              elsif index = REGS'length-1 then
                state <= FINISHED;
              else
                index <= index + 1;
                state <= ISSUE;
              end if;
            end if;
          when DELAY_RESET =>
            if delay_count = CLK_HZ/100 then
              index <= 1;
              state <= ISSUE;
            else
              delay_count <= delay_count + 1;
            end if;
          when FINISHED =>
            done_r <= '1';
            state <= IDLE;
        end case;
      end if;
    end if;
  end process;
end architecture;
