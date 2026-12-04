library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- Three-byte OV7670 SCCB write (0x42, register, value).
-- Both SCCB wires are OPEN DRAIN: external pull-ups are mandatory.
-- The ninth (don't-care) bit is released. This writer does not verify ACK.
entity sccb_write is
  generic (CLK_HZ : positive := 12000000; BUS_HZ : positive := 100000);
  port (
    clk : in std_logic; rst : in std_logic; start : in std_logic;
    reg_addr : in std_logic_vector(7 downto 0);
    reg_value : in std_logic_vector(7 downto 0);
    sioc : inout std_logic; siod : inout std_logic;
    busy : out std_logic; done : out std_logic
  );
end entity;
architecture rtl of sccb_write is
  constant DIVIDER : positive := CLK_HZ / (BUS_HZ*4);
  type state_t is (IDLE, START_A, START_B, BIT_LOW, BIT_HIGH,
                   NINTH_LOW, NINTH_HIGH, STOP_A, STOP_B, STOP_C);
  signal state : state_t := IDLE;
  signal div_count : integer range 0 to DIVIDER-1 := 0;
  signal bit_no : integer range 0 to 7 := 7;
  signal byte_no : integer range 0 to 2 := 0;
  signal byte0, byte1 : std_logic_vector(7 downto 0) := (others=>'0');
  signal scl_low : std_logic := '0';
  signal sda_low : std_logic := '0';
  signal done_r : std_logic := '0';
  signal byte_value : std_logic_vector(7 downto 0);
begin
  assert CLK_HZ >= BUS_HZ*4 and CLK_HZ mod (BUS_HZ*4) = 0
    report "CLK_HZ must be divisible by four times BUS_HZ" severity failure;
  sioc <= '0' when scl_low='1' else 'Z';
  siod <= '0' when sda_low='1' else 'Z';
  busy <= '0' when state=IDLE else '1';
  done <= done_r;
  with byte_no select byte_value <= x"42" when 0, byte0 when 1, byte1 when others;
  process(clk)
  begin
    if rising_edge(clk) then
      done_r <= '0';
      if rst='1' then
        state <= IDLE; div_count <= 0;
        scl_low <= '0'; sda_low <= '0'; bit_no <= 7; byte_no <= 0;
      elsif state=IDLE then
        -- Unlike the original starter, start is checked EVERY system cycle.
        div_count <= 0; scl_low <= '0'; sda_low <= '0';
        if start='1' then
          byte0 <= reg_addr; byte1 <= reg_value;
          byte_no <= 0; bit_no <= 7; state <= START_A;
        end if;
      elsif div_count < DIVIDER-1 then
        div_count <= div_count + 1;
      else
        div_count <= 0;
        case state is
          when IDLE => null;
          when START_A => sda_low <= '1'; state <= START_B;
          when START_B => scl_low <= '1'; state <= BIT_LOW;
          when BIT_LOW =>
            scl_low <= '1';
            if byte_value(bit_no)='0' then sda_low <= '1'; else sda_low <= '0'; end if;
            state <= BIT_HIGH;
          when BIT_HIGH =>
            scl_low <= '0';
            if bit_no=0 then state <= NINTH_LOW;
            else bit_no <= bit_no-1; state <= BIT_LOW; end if;
          when NINTH_LOW => scl_low <= '1'; sda_low <= '0'; state <= NINTH_HIGH;
          when NINTH_HIGH =>
            scl_low <= '0';
            if byte_no=2 then state <= STOP_A;
            else byte_no <= byte_no+1; bit_no <= 7; state <= BIT_LOW; end if;
          when STOP_A => scl_low <= '1'; sda_low <= '1'; state <= STOP_B;
          when STOP_B => scl_low <= '0'; state <= STOP_C;
          when STOP_C => sda_low <= '0'; done_r <= '1'; state <= IDLE;
        end case;
      end if;
    end if;
  end process;
end architecture;
