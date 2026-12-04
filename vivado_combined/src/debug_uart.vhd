-- UART debug port (921600 8N1 over the Cmod A7 USB serial).
-- Commands from the PC (one ASCII byte):
--   'F' : "FRM" + 38400 bytes of the current display frame (RGB565, row-major)
--   'B' : "BOX" + count + 8 x {valid, x1 hi, x1 lo, y1 hi, y1 lo, x2 hi, x2 lo, y2 hi, y2 lo}
--   'S' : "STA" + last inference cycles (4 bytes, big endian) + status byte
--         status = {camera_ok, fifo_overflow, picture_mode, nn_busy, 0000}
-- python/uart_viewer.py speaks this protocol.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fpga_pkg.all;

entity debug_uart is
  generic (CLK_HZ : natural := 100_000_000; BAUD : natural := 921_600);
  port (
    clk  : in  std_logic;
    rst  : in  std_logic;
    rx   : in  std_logic;
    tx   : out std_logic;
    -- frame dump
    lock     : out std_logic;
    lock_buf : in  natural range 0 to 2;
    m_req    : out std_logic;
    m_addr   : out sram_addr_t;
    m_ack    : in  std_logic;
    m_rdata  : in  byte_t;
    -- status
    boxes       : in box_array_t;
    num_boxes   : in natural range 0 to MAX_BOXES;
    last_cycles : in unsigned(31 downto 0);
    status      : in std_logic_vector(7 downto 0)
  );
end entity;

architecture rtl of debug_uart is
  signal rx_v : std_logic;
  signal rx_d : std_logic_vector(7 downto 0);
  signal tx_start, tx_busy : std_logic := '0';
  signal tx_d : std_logic_vector(7 downto 0) := (others => '0');

  type state_t is (S_IDLE, S_HDR, S_LOCKW, S_RD, S_SEND, S_TXW, S_BOX, S_STA);
  signal state, nxt : state_t := S_IDLE;
  signal cmd : std_logic_vector(7 downto 0) := (others => '0');
  signal hdr_i : natural range 0 to 3 := 0;
  signal n : natural range 0 to FRAME_BYTES := 0;
  signal lock_r, req_r : std_logic := '0';
  signal addr_r : unsigned(SRAM_AW-1 downto 0) := (others => '0');
  signal byte_r : byte_t := (others => '0');
  signal snap_boxes : box_array_t := (others => BOX_NONE);
  signal snap_n : natural range 0 to MAX_BOXES := 0;
  signal snap_cyc : unsigned(31 downto 0) := (others => '0');
  signal snap_st : std_logic_vector(7 downto 0) := (others => '0');
  signal wcnt : natural range 0 to 3 := 0;
  signal bi : natural range 0 to MAX_BOXES-1 := 0;   -- box index for 'B'
  signal bj : natural range 0 to 8 := 0;             -- byte within the box

  function box_byte(b : box_t; i : natural) return byte_t is
  begin
    case i is
      when 0 => return "0000000" & b.valid;
      when 1 => return "000000" & std_logic_vector(b.x1(9 downto 8));
      when 2 => return std_logic_vector(b.x1(7 downto 0));
      when 3 => return "000000" & std_logic_vector(b.y1(9 downto 8));
      when 4 => return std_logic_vector(b.y1(7 downto 0));
      when 5 => return "000000" & std_logic_vector(b.x2(9 downto 8));
      when 6 => return std_logic_vector(b.x2(7 downto 0));
      when 7 => return "000000" & std_logic_vector(b.y2(9 downto 8));
      when others => return std_logic_vector(b.y2(7 downto 0));
    end case;
  end function;
begin
  u_rx : entity work.uart_rx generic map (CLK_HZ => CLK_HZ, BAUD => BAUD)
    port map (clk => clk, rst => rst, rx => rx, valid => rx_v, data => rx_d);
  u_tx : entity work.uart_tx generic map (CLK_HZ => CLK_HZ, BAUD => BAUD)
    port map (clk => clk, rst => rst, start => tx_start, data => tx_d, busy => tx_busy, tx => tx);

  lock <= lock_r;
  m_req <= req_r;
  m_addr <= std_logic_vector(addr_r);

  process(clk)
    type hdr_t is array (0 to 2) of byte_t;
    variable hdr : hdr_t;
  begin
    if rising_edge(clk) then
      tx_start <= '0';
      if rst = '1' then
        state <= S_IDLE;
        lock_r <= '0';
        req_r <= '0';
      else
        case state is
          when S_IDLE =>
            if rx_v = '1' and (rx_d = x"46" or rx_d = x"42" or rx_d = x"53") then  -- F B S
              cmd <= rx_d;
              hdr_i <= 0;
              snap_boxes <= boxes;
              snap_n <= num_boxes;
              snap_cyc <= last_cycles;
              snap_st <= status;
              state <= S_HDR;
            end if;

          when S_HDR =>                          -- 3-byte ASCII header
            if    cmd = x"46" then hdr := (x"46", x"52", x"4D");   -- "FRM"
            elsif cmd = x"42" then hdr := (x"42", x"4F", x"58");   -- "BOX"
            else                   hdr := (x"53", x"54", x"41");   -- "STA"
            end if;
            if hdr_i = 3 then
              n <= 0;
              if cmd = x"46" then
                lock_r <= '1';
                wcnt <= 0;
                state <= S_LOCKW;
              elsif cmd = x"42" then
                state <= S_BOX;
              else
                state <= S_STA;
              end if;
            else
              tx_d <= hdr(hdr_i);
              tx_start <= '1';
              hdr_i <= hdr_i + 1;
              nxt <= S_HDR;
              state <= S_TXW;
            end if;

          when S_LOCKW =>                        -- let frame_buffer_mgr latch the buffer
            if wcnt = 3 then
              addr_r <= frame_addr(lock_buf);
              req_r <= '1';
              state <= S_RD;
            else
              wcnt <= wcnt + 1;
            end if;

          when S_RD =>
            if m_ack = '1' then
              req_r <= '0';
              tx_d <= m_rdata;
              tx_start <= '1';
              nxt <= S_SEND;
              state <= S_TXW;
            end if;

          when S_SEND =>
            if n = FRAME_BYTES - 1 then
              lock_r <= '0';
              state <= S_IDLE;
            else
              n <= n + 1;
              addr_r <= addr_r + 1;
              req_r <= '1';
              state <= S_RD;
            end if;

          when S_BOX =>                          -- count byte then 8 x 9 bytes
            if n = 1 + MAX_BOXES * 9 then
              state <= S_IDLE;
            else
              if n = 0 then
                tx_d <= std_logic_vector(to_unsigned(snap_n, 8));
                bi <= 0; bj <= 0;
              else
                tx_d <= box_byte(snap_boxes(bi), bj);
                if bj = 8 then
                  bj <= 0;
                  if bi < MAX_BOXES-1 then bi <= bi + 1; end if;
                else
                  bj <= bj + 1;
                end if;
              end if;
              tx_start <= '1';
              n <= n + 1;
              nxt <= S_BOX;
              state <= S_TXW;
            end if;

          when S_STA =>
            if n = 5 then
              state <= S_IDLE;
            else
              case n is
                when 0 => tx_d <= std_logic_vector(snap_cyc(31 downto 24));
                when 1 => tx_d <= std_logic_vector(snap_cyc(23 downto 16));
                when 2 => tx_d <= std_logic_vector(snap_cyc(15 downto 8));
                when 3 => tx_d <= std_logic_vector(snap_cyc(7 downto 0));
                when others => tx_d <= snap_st;
              end case;
              tx_start <= '1';
              n <= n + 1;
              nxt <= S_STA;
              state <= S_TXW;
            end if;

          when S_TXW =>                          -- wait for the byte to go out
            if tx_start = '0' and tx_busy = '0' then
              state <= nxt;
            end if;
        end case;
      end if;
    end if;
  end process;
end architecture;
