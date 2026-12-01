-- Pops camera bytes from the CDC FIFO and writes them into the current
-- camera frame buffer. A byte flagged sof restarts the frame at offset 0.
-- frame_done pulses after exactly FRAME_BYTES bytes; short frames (sof
-- arriving early) are discarded, extra bytes are ignored until the next sof.
-- After frame_done, pause input for one clock so frame_buffer_mgr can rotate
-- buf before a queued SOF is accepted. Never pop the source during reset.
--
-- Data path: camera FIFO -> one-byte holding registers -> shared SRAM port.
-- The camera's clock-domain crossing is handled upstream, not in this module.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fpga_pkg.all;

entity cam_writer is
  port (
    clk        : in  std_logic;
    rst        : in  std_logic;
    enable     : in  std_logic; -- camera initialised
    s_valid    : in  std_logic;
    s_sof      : in  std_logic;
    s_data     : in  byte_t;
    s_ready    : out std_logic;
    buf        : in  natural range 0 to 2; -- from frame_buffer_mgr
    frame_done : out std_logic;
    -- Write-only SRAM port: hold request/address/data until m_ack = '1'.
    m_req   : out std_logic;
    m_addr  : out sram_addr_t;
    m_wdata : out byte_t;
    m_ack   : in  std_logic
  );
end entity;

architecture rtl of cam_writer is
  ---------------------------------------------------------------------------
  -- Writer state and the byte currently waiting for SRAM
  ---------------------------------------------------------------------------
  -- WAIT_SOF discards bytes until a frame starts; POP waits for another byte;
  -- WRITE holds one accepted byte while the SRAM controller completes it.
  type state_t is (S_WAIT_SOF, S_POP, S_WRITE);
  signal state : state_t := S_WAIT_SOF;
  -- offs counts bytes submitted in this frame, including an unacknowledged
  -- byte. Once that byte completes, offs is also the next byte's offset.
  signal offs  : natural range 0 to FRAME_BYTES := 0;
  -- Snapshot the buffer's address at SOF; do not follow buf halfway through.
  signal base  : unsigned(SRAM_AW-1 downto 0) := (others => '0');
  signal req_r : std_logic := '0';
  signal addr_r : sram_addr_t := (others => '0');
  signal data_r : byte_t := (others => '0');
  signal done_r : std_logic := '0';
  signal pop : std_logic;
begin
  -- These registered values remain stable while a write is outstanding.
  m_req <= req_r;
  m_addr <= addr_r;
  m_wdata <= data_r;
  frame_done <= done_r;

  ---------------------------------------------------------------------------
  -- Input handshake and backpressure
  ---------------------------------------------------------------------------
  -- A byte is consumed on a clock edge with s_valid and s_ready both high.
  -- If SRAM is busy, stop popping the FIFO so its next byte is not lost.
  -- An ordinary byte can replace the completed write on its ack edge.
  -- A new SOF takes the idle/POP path so the new frame's base is latched.
  -- done_r forces one pause clock while frame_buffer_mgr updates buf.
  pop <= '1' when rst = '0' and done_r = '0' and
                  s_valid = '1' and enable = '1' and
                  (((state = S_WAIT_SOF or state = S_POP) and req_r = '0') or
                   (state = S_WRITE and m_ack = '1' and s_sof = '0' and offs < FRAME_BYTES))
         else '0';
  s_ready <= pop;

  process(clk)
  begin
    if rising_edge(clk) then
      -- Default low makes frame_done a one-clock pulse, not a held flag.
      done_r <= '0';
      if rst = '1' then
        -- Discard any partial frame and require a fresh SOF after reset.
        state <= S_WAIT_SOF;
        req_r <= '0';
        offs <= 0;
      else
        case state is
          when S_WAIT_SOF | S_POP =>
            if pop = '1' then
              if s_sof = '1' then
                -- Start at byte zero, even if the previous frame was short.
                -- That incomplete frame never generates frame_done.
                base <= frame_addr(buf);          -- latch target buffer per frame
                addr_r <= std_logic_vector(frame_addr(buf));
                data_r <= s_data;
                req_r <= '1';
                offs <= 1;
                state <= S_WRITE;
              elsif state = S_POP then
                -- Continue the frame at its next sequential byte address.
                addr_r <= std_logic_vector(base + to_unsigned(offs, SRAM_AW));
                data_r <= s_data;
                req_r <= '1';
                offs <= offs + 1;
                state <= S_WRITE;
              end if;                             -- else: drop bytes until sof
            end if;
          when S_WRITE =>
            -- Do not change this transaction until the controller acks it.
            if m_ack = '1' then
              req_r <= '0';
              if pop = '1' then                   -- next byte, back-to-back
                -- Keep req high, but replace the acknowledged transaction
                -- with the next byte. The controller handles its ack guard.
                addr_r <= std_logic_vector(base + to_unsigned(offs, SRAM_AW));
                data_r <= s_data;
                req_r <= '1';
                offs <= offs + 1;
              elsif offs = FRAME_BYTES then
                -- Publish only after the LAST byte has reached SRAM.
                -- Extra bytes are then discarded until the next SOF.
                done_r <= '1';
                state <= S_WAIT_SOF;
              else
                -- The FIFO has no acceptable next byte yet; wait for one.
                state <= S_POP;
              end if;
            end if;
        end case;
      end if;
    end if;
  end process;
end architecture;