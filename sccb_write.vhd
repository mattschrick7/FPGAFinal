library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Write-only 3-byte OV7670 SCCB transaction: ID (0x42), register, value.
-- SIOC is driven push-pull; SIOD is open-drain (external pull-up required).
-- The ninth SCCB bit is treated as don't-care, per SCCB protocol.
entity sccb_write is
  generic (CLK_HZ : positive := 12000000; BUS_HZ : positive := 100000);
  port (
    clk       : in    std_logic;
    rst       : in    std_logic;
    start     : in    std_logic;
    reg_addr  : in    std_logic_vector(7 downto 0);
    reg_value : in    std_logic_vector(7 downto 0);
    sioc      : out   std_logic;
    siod      : inout std_logic;
    busy      : out   std_logic;
    done      : out   std_logic
  );
end entity;

architecture rtl of sccb_write is
  constant DIVIDER : positive := CLK_HZ / (BUS_HZ * 4);
  type state_t is (IDLE, START_A, START_B, BIT_LOW, BIT_HIGH,
                   NINTH_LOW, NINTH_HIGH, STOP_A, STOP_B, STOP_C);
  signal state : state_t := IDLE;
  signal div_count : integer range 0 to DIVIDER-1 := 0;
  signal bit_no : integer range 0 to 7 := 7;
  signal byte_no : integer range 0 to 2 := 0;
  signal byte0, byte1 : std_logic_vector(7 downto 0) := (others => '0');
  signal sioc_r : std_logic := '1';
  signal drive_low : std_logic := '0';
  signal done_r : std_logic := '0';
  signal byte_value : std_logic_vector(7 downto 0);
begin
  assert CLK_HZ >= BUS_HZ * 4 and CLK_HZ mod (BUS_HZ * 4) = 0
    report "CLK_HZ must be an integer multiple of 4*BUS_HZ" severity failure;
  sioc <= sioc_r;
  siod <= '0' when drive_low = '1' else 'Z';
  busy <= '0' when state = IDLE else '1';
  done <= done_r;
  with byte_no select byte_value <=
    x"42" when 0, byte0 when 1, byte1 when others;

  process(clk)
  begin
    if rising_edge(clk) then
      done_r <= '0';
      if rst = '1' then
        state <= IDLE;
        div_count <= 0;
        sioc_r <= '1';
        drive_low <= '0';
        bit_no <= 7;
        byte_no <= 0;
      elsif div_count < DIVIDER-1 then
        div_count <= div_count + 1;
      else
        div_count <= 0;
        case state is
          when IDLE =>
            sioc_r <= '1';
            drive_low <= '0';
            if start = '1' then
              byte0 <= reg_addr;
              byte1 <= reg_value;
              byte_no <= 0;
              bit_no <= 7;
              state <= START_A;
            end if;
          when START_A =>
            -- SCCB start: SDA falls while SCL is high.
            drive_low <= '1';
            state <= START_B;
          when START_B =>
            sioc_r <= '0';
            state <= BIT_LOW;
          when BIT_LOW =>
            sioc_r <= '0';
            if byte_value(bit_no) = '0' then
              drive_low <= '1';
            else
              drive_low <= '0';
            end if;
            state <= BIT_HIGH;
          when BIT_HIGH =>
            sioc_r <= '1';
            if bit_no = 0 then
              state <= NINTH_LOW;
            else
              bit_no <= bit_no - 1;
              state <= BIT_LOW;
            end if;
          when NINTH_LOW =>
            sioc_r <= '0';
            drive_low <= '0';
            state <= NINTH_HIGH;
          when NINTH_HIGH =>
            sioc_r <= '1';
            if byte_no = 2 then
              state <= STOP_A;
            else
              byte_no <= byte_no + 1;
              bit_no <= 7;
              state <= BIT_LOW;
            end if;
          when STOP_A =>
            sioc_r <= '0';
            drive_low <= '1';
            state <= STOP_B;
          when STOP_B =>
            sioc_r <= '1';
            state <= STOP_C;
          when STOP_C =>
            drive_low <= '0';
            done_r <= '1';
            state <= IDLE;
        end case;
      end if;
    end if;
  end process;
end architecture;
