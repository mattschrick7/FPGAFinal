-- Replaces Tyson's copyEngine (which read the image from a file in simulation).
-- Reads the locked 160x120 RGB565 camera frame from SRAM, resizes it to
-- 128x96 (nearest neighbour, src = dst*5>>2, same as rtl/nn/nn_input_loader)
-- and emits the fmap words copyEngine produced:
--   2 pixels per 64-bit word, lanes 0-2 = B,G,R of the even pixel,
--   lanes 4-6 = B,G,R of the odd pixel, lanes 3/7 = 0, each value - 128.
-- Word n goes to fmap address n (nn.vhd adds IN_BASE). Same port as copyEngine
-- plus the SRAM read port.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fpga_pkg.all;
use work.tnn_pkg.all;

entity tyson_loader is
  port (
    clk     : in  std_logic;
    rst     : in  std_logic;
    start   : in  std_logic;
    done    : out std_logic;
    data    : out word_t;
    addr    : out unsigned(FMAP_ADDR_W-1 downto 0);
    valid   : out std_logic;
    src_buf : in  natural range 0 to 2;
    m_req   : out std_logic;
    m_addr  : out sram_addr_t;
    m_ack   : in  std_logic;
    m_rdata : in  byte_t
  );
end entity;

architecture rtl of tyson_loader is
  constant NN_W : natural := 128;
  constant NN_H : natural := 96;
  type state_t is (S_IDLE, S_PIX, S_RHI, S_RLO, S_EMIT, S_DONE);
  signal state : state_t := S_IDLE;
  signal y : natural range 0 to NN_H-1 := 0;
  signal x : natural range 0 to NN_W-1 := 0;
  signal hi : byte_t := (others => '0');
  signal word : word_t := (others => '0');
  signal widx : unsigned(FMAP_ADDR_W-1 downto 0) := (others => '0');
  signal src : unsigned(SRAM_AW-1 downto 0) := (others => '0');
  signal req_r, done_r, valid_r : std_logic := '0';
  signal addr_r : unsigned(SRAM_AW-1 downto 0) := (others => '0');

  -- 8-bit colour value minus 128 (flip the MSB), as copyEngine did
  function m128(v : std_logic_vector(7 downto 0)) return std_logic_vector is
  begin
    return (not v(7)) & v(6 downto 0);
  end function;
begin
  m_req <= req_r;
  m_addr <= std_logic_vector(addr_r);
  done <= done_r;
  valid <= valid_r;
  data <= word;
  addr <= widx - 1;            -- widx is already advanced when valid is high

  process(clk)
    variable sy, sx : natural range 0 to 255;
    variable w : std_logic_vector(15 downto 0);
    variable r5, b5 : std_logic_vector(4 downto 0);
    variable g6 : std_logic_vector(5 downto 0);
    variable lane0 : natural range 0 to 4;
  begin
    if rising_edge(clk) then
      done_r <= '0';
      valid_r <= '0';
      if rst = '1' then
        state <= S_IDLE;
        req_r <= '0';
      else
        case state is
          when S_IDLE =>
            if start = '1' then
              src <= frame_addr(src_buf);
              y <= 0; x <= 0;
              widx <= (others => '0');
              word <= (others => '0');
              state <= S_PIX;
            end if;
          when S_PIX =>
            sy := (y * 5) / 4;
            sx := (x * 5) / 4;
            addr_r <= src + to_unsigned((sy * FRAME_W + sx) * 2, SRAM_AW);
            req_r <= '1';
            state <= S_RHI;
          when S_RHI =>
            if m_ack = '1' then
              hi <= m_rdata;
              addr_r <= addr_r + 1;
              state <= S_RLO;
            end if;
          when S_RLO =>
            if m_ack = '1' then
              req_r <= '0';
              w := hi & m_rdata;
              r5 := w(15 downto 11); g6 := w(10 downto 5); b5 := w(4 downto 0);
              if x mod 2 = 0 then lane0 := 0; else lane0 := 4; end if;
              word(8*lane0+7  downto 8*lane0)    <= m128(b5 & b5(4 downto 2));
              word(8*lane0+15 downto 8*lane0+8)  <= m128(g6 & g6(5 downto 4));
              word(8*lane0+23 downto 8*lane0+16) <= m128(r5 & r5(4 downto 2));
              word(8*lane0+31 downto 8*lane0+24) <= (others => '0');
              if x mod 2 = 1 then
                state <= S_EMIT;
              else
                x <= x + 1;
                state <= S_PIX;
              end if;
            end if;
          when S_EMIT =>
            valid_r <= '1';
            widx <= widx + 1;
            if x = NN_W-1 then
              x <= 0;
              if y = NN_H-1 then
                state <= S_DONE;           -- done one cycle after the last word
                                           -- (as copyEngine), so nn.vhd stores it
              else
                y <= y + 1;
                state <= S_PIX;
              end if;
            else
              x <= x + 1;
              state <= S_PIX;
            end if;
          when S_DONE =>
            done_r <= '1';
            state <= S_IDLE;
        end case;
      end if;
    end if;
  end process;
end architecture;
