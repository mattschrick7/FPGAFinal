-- Converts a 160x120 RGB565 camera frame into the 128x96x4 network input
-- tensor (B, G, R, 0 as uint8) at NN_IN_BASE.
--   nearest-neighbour resize: src = (dst * 5) >> 2
--   5/6-bit -> 8-bit by bit replication (R8 = R5<<3 | R5>>2, ...)
-- Matches load_nn_input() in python/yunet_model.py.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fpga_pkg.all;
use work.nn_config_pkg.all;

entity nn_input_loader is
  port (
    clk   : in  std_logic;
    rst   : in  std_logic;
    start : in  std_logic;
    busy  : out std_logic;
    done  : out std_logic;
    src_buf : in natural range 0 to 2;           -- frame buffer to read (locked)
    m_req   : out std_logic;
    m_we    : out std_logic;
    m_addr  : out sram_addr_t;
    m_wdata : out byte_t;
    m_ack   : in  std_logic;
    m_rdata : in  byte_t
  );
end entity;

architecture rtl of nn_input_loader is
  constant NN_W : natural := 128;
  constant NN_H : natural := 96;
  type state_t is (S_IDLE, S_PIX, S_RHI, S_RLO, S_WR);
  signal state : state_t := S_IDLE;
  signal y : natural range 0 to NN_H-1 := 0;
  signal x : natural range 0 to NN_W-1 := 0;
  signal k : natural range 0 to 3 := 0;
  signal hi : byte_t := (others => '0');
  signal bgr : byte_array_t(0 to 3) := (others => (others => '0'));
  signal src : unsigned(SRAM_AW-1 downto 0) := (others => '0');
  signal oaddr : unsigned(SRAM_AW-1 downto 0) := (others => '0');
  signal req_r, we_r, busy_r, done_r : std_logic := '0';
  signal addr_r : unsigned(SRAM_AW-1 downto 0) := (others => '0');
  signal wd_r : byte_t := (others => '0');
begin
  m_req <= req_r; m_we <= we_r; m_addr <= std_logic_vector(addr_r); m_wdata <= wd_r;
  busy <= busy_r; done <= done_r;

  process(clk)
    variable sy, sx : natural range 0 to 255;
    variable w : std_logic_vector(15 downto 0);
    variable r5, b5 : std_logic_vector(4 downto 0);
    variable g6 : std_logic_vector(5 downto 0);
  begin
    if rising_edge(clk) then
      done_r <= '0';
      if rst = '1' then
        state <= S_IDLE;
        req_r <= '0';
        busy_r <= '0';
      else
        case state is
          when S_IDLE =>
            if start = '1' then
              busy_r <= '1';
              src <= frame_addr(src_buf);
              oaddr <= to_unsigned(NN_IN_BASE, SRAM_AW);
              y <= 0; x <= 0;
              state <= S_PIX;
            end if;
          when S_PIX =>
            sy := (y * 5) / 4;
            sx := (x * 5) / 4;
            addr_r <= src + to_unsigned((sy * FRAME_W + sx) * 2, SRAM_AW);
            req_r <= '1'; we_r <= '0';
            state <= S_RHI;
          when S_RHI =>
            if m_ack = '1' then
              hi <= m_rdata;
              addr_r <= addr_r + 1;
              state <= S_RLO;
            end if;
          when S_RLO =>
            if m_ack = '1' then
              w := hi & m_rdata;
              r5 := w(15 downto 11); g6 := w(10 downto 5); b5 := w(4 downto 0);
              bgr(0) <= b5 & b5(4 downto 2);
              bgr(1) <= g6 & g6(5 downto 4);
              bgr(2) <= r5 & r5(4 downto 2);
              bgr(3) <= x"00";
              we_r <= '1';
              addr_r <= oaddr;
              wd_r <= b5 & b5(4 downto 2);
              k <= 0;
              state <= S_WR;
            end if;
          when S_WR =>
            if m_ack = '1' then
              if k = 3 then
                req_r <= '0'; we_r <= '0';
                oaddr <= oaddr + 4;
                if x = NN_W-1 then
                  x <= 0;
                  if y = NN_H-1 then
                    busy_r <= '0';
                    done_r <= '1';
                    state <= S_IDLE;
                  else
                    y <= y + 1;
                    state <= S_PIX;
                  end if;
                else
                  x <= x + 1;
                  state <= S_PIX;
                end if;
              else
                k <= k + 1;
                addr_r <= addr_r + 1;
                wd_r <= bgr(k + 1);
              end if;
            end if;
        end case;
      end if;
    end if;
  end process;
end architecture;
