-- Pops camera bytes from the CDC FIFO and writes them into the current
-- camera frame buffer. A byte flagged sof restarts the frame at offset 0.
-- frame_done pulses after exactly FRAME_BYTES bytes; short frames (sof
-- arriving early) are discarded, extra bytes are ignored until the next sof.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fpga_pkg.all;

entity cam_writer is
  port (
    clk        : in  std_logic;
    rst        : in  std_logic;
    enable     : in  std_logic;                  -- camera initialised
    s_valid    : in  std_logic;
    s_sof      : in  std_logic;
    s_data     : in  byte_t;
    s_ready    : out std_logic;
    buf        : in  natural range 0 to 2;       -- from frame_buffer_mgr
    frame_done : out std_logic;
    -- SRAM port
    m_req   : out std_logic;
    m_addr  : out sram_addr_t;
    m_wdata : out byte_t;
    m_ack   : in  std_logic
  );
end entity;

architecture rtl of cam_writer is
  type state_t is (S_WAIT_SOF, S_POP, S_WRITE);
  signal state : state_t := S_WAIT_SOF;
  signal offs  : natural range 0 to FRAME_BYTES := 0;
  signal base  : unsigned(SRAM_AW-1 downto 0) := (others => '0');
  signal req_r : std_logic := '0';
  signal addr_r : sram_addr_t := (others => '0');
  signal data_r : byte_t := (others => '0');
  signal done_r : std_logic := '0';
  signal pop : std_logic;
begin
  m_req <= req_r;
  m_addr <= addr_r;
  m_wdata <= data_r;
  frame_done <= done_r;

  -- pop a byte when idle, or right as the previous write completes so the
  -- next write goes out back-to-back (a sof byte always goes through S_POP)
  pop <= '1' when s_valid = '1' and enable = '1' and
                  (((state = S_WAIT_SOF or state = S_POP) and req_r = '0') or
                   (state = S_WRITE and m_ack = '1' and s_sof = '0' and offs < FRAME_BYTES))
         else '0';
  s_ready <= pop;

  process(clk)
  begin
    if rising_edge(clk) then
      done_r <= '0';
      if rst = '1' then
        state <= S_WAIT_SOF;
        req_r <= '0';
        offs <= 0;
      else
        case state is
          when S_WAIT_SOF | S_POP =>
            if pop = '1' then
              if s_sof = '1' then
                base <= frame_addr(buf);          -- latch target buffer per frame
                addr_r <= std_logic_vector(frame_addr(buf));
                data_r <= s_data;
                req_r <= '1';
                offs <= 1;
                state <= S_WRITE;
              elsif state = S_POP then
                addr_r <= std_logic_vector(base + to_unsigned(offs, SRAM_AW));
                data_r <= s_data;
                req_r <= '1';
                offs <= offs + 1;
                state <= S_WRITE;
              end if;                             -- else: drop bytes until sof
            end if;
          when S_WRITE =>
            if m_ack = '1' then
              req_r <= '0';
              if pop = '1' then                   -- next byte, back-to-back
                addr_r <= std_logic_vector(base + to_unsigned(offs, SRAM_AW));
                data_r <= s_data;
                req_r <= '1';
                offs <= offs + 1;
              elsif offs = FRAME_BYTES then
                done_r <= '1';
                state <= S_WAIT_SOF;
              else
                state <= S_POP;
              end if;
            end if;
        end case;
      end if;
    end if;
  end process;
end architecture;
