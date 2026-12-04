-- Detection loop around Tyson's NN, with the same ports as rtl/nn/nn_top.vhd
-- so top.vhd can pick either network (generic USE_TYSON_NN).
--   lock the newest frame -> tyson_nn copies it from SRAM into its own BRAM
--   (frame released) -> 41 layers in BRAM -> tyson_post decodes the heads ->
--   publish boxes -> repeat.
-- Tyson's NN keeps all activations in on-chip RAM, so it only reads the SRAM
-- while loading the frame (m_we is always 0).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fpga_pkg.all;
use work.tnn_pkg.all;

entity tyson_top is
  port (
    clk        : in  std_logic;
    rst        : in  std_logic;
    enable     : in  std_logic;
    have_frame : in  std_logic;
    lock       : out std_logic;
    lock_buf   : in  natural range 0 to 2;
    boxes      : out box_array_t;
    num_boxes  : out natural range 0 to MAX_BOXES;
    boxes_upd  : out std_logic;
    busy       : out std_logic;
    last_cycles: out unsigned(31 downto 0);
    m_req   : out std_logic;
    m_we    : out std_logic;
    m_addr  : out sram_addr_t;
    m_wdata : out byte_t;
    m_ack   : in  std_logic;
    m_rdata : in  byte_t;
    -- NN feature-map RAM writes, for the testbench (leave open)
    dbg_wr_en   : out std_logic;
    dbg_wr_addr : out unsigned(FMAP_ADDR_W-1 downto 0);
    dbg_wr_data : out word_t
  );
end entity;

architecture rtl of tyson_top is
  type state_t is (S_IDLE, S_LOCK, S_RUN, S_POST);
  signal state : state_t := S_IDLE;
  signal lock_r : std_logic := '0';
  signal wait_c : natural range 0 to 3 := 0;
  signal nn_start, nn_done, nn_loaded, pp_start, pp_done : std_logic := '0';
  signal h_valid : std_logic;
  signal h_data : word_t;
  signal h_scale : unsigned(1 downto 0);
  signal h_cell : unsigned(7 downto 0);
  signal pp_boxes : box_array_t;
  signal pp_n : natural range 0 to MAX_BOXES;
  signal boxes_r : box_array_t := (others => BOX_NONE);
  signal n_r : natural range 0 to MAX_BOXES := 0;
  signal upd_r : std_logic := '0';
  signal cyc, last_r : unsigned(31 downto 0) := (others => '0');
begin
  lock <= lock_r;
  boxes <= boxes_r;
  num_boxes <= n_r;
  boxes_upd <= upd_r;
  busy <= '0' when state = S_IDLE else '1';
  last_cycles <= last_r;
  m_we <= '0';
  m_wdata <= (others => '0');

  u_nn : entity work.tyson_nn
    port map (
      clk => clk, rst => rst, start => nn_start, busy => open, done => nn_done,
      PixelCounter => open,
      head_valid => h_valid, head_data => h_data, head_scale => h_scale, head_cell => h_cell,
      load_done => nn_loaded, src_buf => lock_buf,
      m_req => m_req, m_addr => m_addr, m_ack => m_ack, m_rdata => m_rdata,
      dbg_wr_en => dbg_wr_en, dbg_wr_addr => dbg_wr_addr, dbg_wr_data => dbg_wr_data);

  u_post : entity work.tyson_post
    port map (
      clk => clk, rst => rst,
      head_valid => h_valid, head_data => h_data, head_scale => h_scale, head_cell => h_cell,
      start => pp_start, busy => open, done => pp_done,
      boxes => pp_boxes, num_boxes => pp_n);

  process(clk)
  begin
    if rising_edge(clk) then
      nn_start <= '0'; pp_start <= '0'; upd_r <= '0';
      cyc <= cyc + 1;
      if rst = '1' then
        state <= S_IDLE;
        lock_r <= '0';
        boxes_r <= (others => BOX_NONE);
        n_r <= 0;
      else
        if nn_loaded = '1' then
          lock_r <= '0';                           -- frame copied, release it
        end if;
        case state is
          when S_IDLE =>
            if enable = '1' and have_frame = '1' then
              lock_r <= '1';
              wait_c <= 0;
              cyc <= (others => '0');
              state <= S_LOCK;
            end if;
          when S_LOCK =>                           -- give the manager a cycle to latch
            if wait_c = 2 then
              nn_start <= '1';
              state <= S_RUN;
            else
              wait_c <= wait_c + 1;
            end if;
          when S_RUN =>
            if nn_done = '1' and nn_start = '0' then
              pp_start <= '1';
              state <= S_POST;
            end if;
          when S_POST =>
            if pp_done = '1' then
              boxes_r <= pp_boxes;
              n_r <= pp_n;
              upd_r <= '1';
              last_r <= cyc;
              state <= S_IDLE;
            end if;
        end case;
      end if;
    end if;
  end process;
end architecture;
