-- SCCB (I2C-compatible) 3-phase write: [start] ID, reg, data [stop].
-- Write-only, so the 9th "don't care" bit of each byte is simply released.
-- SIOC is driven push-pull; SIOD is open-drain (needs a pull-up).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity sccb_master is
  generic (
    CLK_HZ  : natural := 100_000_000;
    SCCB_HZ : natural := 100_000;
    DEV_ID  : std_logic_vector(7 downto 0) := x"42"   -- OV7670 write address
  );
  port (
    clk      : in  std_logic;
    rst      : in  std_logic;
    start    : in  std_logic;
    busy     : out std_logic;
    done     : out std_logic;
    reg_addr : in  std_logic_vector(7 downto 0);
    reg_data : in  std_logic_vector(7 downto 0);
    sioc     : out std_logic;
    siod_low : out std_logic        -- '1' = pull SIOD low, '0' = release
  );
end entity;

architecture rtl of sccb_master is
  constant QTR : natural := CLK_HZ / (4 * SCCB_HZ);
  type state_t is (S_IDLE, S_START, S_BITS, S_STOP);
  signal state  : state_t := S_IDLE;
  signal tick_c : natural range 0 to QTR-1 := 0;
  signal phase  : natural range 0 to 3 := 0;
  signal bitn   : natural range 0 to 26 := 0;
  signal shreg  : std_logic_vector(26 downto 0) := (others => '1');
  signal sioc_r : std_logic := '1';
  signal sdl_r  : std_logic := '0';
  signal done_r : std_logic := '0';
begin
  busy <= '0' when state = S_IDLE else '1';
  done <= done_r;
  sioc <= sioc_r;
  siod_low <= sdl_r;

  process(clk)
    variable tick : boolean;
  begin
    if rising_edge(clk) then
      done_r <= '0';
      tick := (tick_c = QTR-1);
      if state = S_IDLE or tick then
        tick_c <= 0;
      else
        tick_c <= tick_c + 1;
      end if;

      if rst = '1' then
        state <= S_IDLE;
        sioc_r <= '1';
        sdl_r <= '0';
        phase <= 0;
      else
        case state is
          when S_IDLE =>
            sioc_r <= '1';
            sdl_r  <= '0';
            if start = '1' then
              -- '1' bits in the shift register = release SIOD (Z, pulled high)
              shreg <= DEV_ID & '1' & reg_addr & '1' & reg_data & '1';
              phase <= 0;
              state <= S_START;
            end if;

          when S_START =>
            if tick then
              case phase is
                when 0 => sioc_r <= '1'; sdl_r <= '0';
                when 1 => sdl_r <= '1';                 -- SIOD falls while SIOC high
                when 2 => sioc_r <= '0';
                when 3 => null;
              end case;
              if phase = 3 then
                phase <= 0;
                bitn  <= 0;
                state <= S_BITS;
              else
                phase <= phase + 1;
              end if;
            end if;

          when S_BITS =>
            if tick then
              case phase is
                when 0 => sioc_r <= '0'; sdl_r <= not shreg(26);
                when 1 => sioc_r <= '1';
                when 2 => sioc_r <= '1';
                when 3 => sioc_r <= '0';
              end case;
              if phase = 3 then
                phase <= 0;
                shreg <= shreg(25 downto 0) & '1';
                if bitn = 26 then
                  state <= S_STOP;
                else
                  bitn <= bitn + 1;
                end if;
              else
                phase <= phase + 1;
              end if;
            end if;

          when S_STOP =>
            if tick then
              case phase is
                when 0 => sioc_r <= '0'; sdl_r <= '1';
                when 1 => sioc_r <= '1';
                when 2 => sdl_r <= '0';                 -- SIOD rises while SIOC high
                when 3 => null;
              end case;
              if phase = 3 then
                phase <= 0;
                done_r <= '1';
                state <= S_IDLE;
              else
                phase <= phase + 1;
              end if;
            end if;
        end case;
      end if;
    end if;
  end process;
end architecture;
