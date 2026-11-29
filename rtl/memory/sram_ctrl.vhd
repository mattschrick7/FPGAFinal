-- Asynchronous SRAM controller (IS61WV5128BLL-10, 512K x 8, on the Cmod A7)
-- with a built-in fixed-priority arbiter. Port 0 has the highest priority.
--
-- Port protocol (every master):
--   * Raise p_req(i) with p_we/p_addr/p_wdata valid and hold them stable.
--   * The controller pulses p_ack(i) for one cycle when the access is done.
--     For reads, rdata is valid in that same cycle.
--   * On the ack cycle the master may drop req, or present the next request
--     (registered on that edge) to go back-to-back.
--
-- Timing at 100 MHz: read = accept + 2 cycles (data sampled 20 ns after the
-- address is driven, tAA = 10 ns); write = WE low for 2 cycles (20 ns,
-- tPWE >= 8 ns). Around 4-5 cycles per access including the ack cycle.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fpga_pkg.all;

entity sram_ctrl is
  generic (N : positive := NUM_SRAM_PORTS);
  port (
    clk     : in  std_logic;
    rst     : in  std_logic;
    p_req   : in  std_logic_vector(N-1 downto 0);
    p_we    : in  std_logic_vector(N-1 downto 0);
    p_addr  : in  sram_addr_array_t(0 to N-1);
    p_wdata : in  byte_array_t(0 to N-1);
    p_ack   : out std_logic_vector(N-1 downto 0);
    rdata   : out byte_t;
    -- SRAM pins (tristate is done at the top level)
    sram_addr : out sram_addr_t;
    sram_dq_o : out byte_t;
    sram_dq_i : in  byte_t;
    sram_dq_oe: out std_logic;
    sram_ce_n : out std_logic;
    sram_oe_n : out std_logic;
    sram_we_n : out std_logic
  );
end entity;

architecture rtl of sram_ctrl is
  type state_t is (S_IDLE, S_RD1, S_RD2, S_WR1, S_WR2, S_WR3);
  signal state : state_t := S_IDLE;
  signal owner : natural range 0 to N-1 := 0;
  signal ack_r : std_logic_vector(N-1 downto 0) := (others => '0');
  signal rdata_r : byte_t := (others => '0');

  signal a_r  : sram_addr_t := (others => '0');
  signal do_r : byte_t := (others => '0');
  signal oe_r : std_logic := '0';
  signal oen_r, wen_r : std_logic := '1';
  attribute IOB : string;
  attribute IOB of a_r, do_r, oen_r, wen_r : signal is "TRUE";
begin
  sram_addr  <= a_r;
  sram_dq_o  <= do_r;
  sram_dq_oe <= oe_r;
  sram_ce_n  <= '0';
  sram_oe_n  <= oen_r;
  sram_we_n  <= wen_r;
  p_ack <= ack_r;
  rdata <= rdata_r;

  process(clk)
    variable sel : integer range -1 to N-1;
  begin
    if rising_edge(clk) then
      ack_r <= (others => '0');
      if rst = '1' then
        state <= S_IDLE;
        oe_r <= '0';
        oen_r <= '1';
        wen_r <= '1';
      else
        case state is
          when S_IDLE =>
            oen_r <= '1';
            wen_r <= '1';
            sel := -1;
            if unsigned(ack_r) = 0 then          -- not on the cycle we just acked
              for i in N-1 downto 0 loop
                if p_req(i) = '1' then
                  sel := i;
                end if;
              end loop;
            end if;
            if sel >= 0 then
              owner <= sel;
              a_r <= p_addr(sel);
              if p_we(sel) = '1' then
                do_r <= p_wdata(sel);
                oe_r <= '1';
                state <= S_WR1;
              else
                oe_r <= '0';
                oen_r <= '0';
                state <= S_RD1;
              end if;
            end if;
          when S_RD1 =>
            state <= S_RD2;
          when S_RD2 =>
            rdata_r <= sram_dq_i;
            oen_r <= '1';
            ack_r(owner) <= '1';
            state <= S_IDLE;
          when S_WR1 =>
            wen_r <= '0';
            state <= S_WR2;
          when S_WR2 =>
            state <= S_WR3;
          when S_WR3 =>
            wen_r <= '1';
            ack_r(owner) <= '1';
            state <= S_IDLE;
        end case;
      end if;
    end if;
  end process;
end architecture;
