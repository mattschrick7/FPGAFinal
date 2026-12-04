-- Detection loop: lock the newest frame -> load the network input ->
-- run YuNet -> post-process -> publish boxes -> repeat.
-- The three stages share one SRAM port (they never run at the same time).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fpga_pkg.all;

entity nn_top is
  port (
    clk        : in  std_logic;
    rst        : in  std_logic;
    enable     : in  std_logic;                  -- run continuously while high
    have_frame : in  std_logic;
    -- frame lock (frame_buffer_mgr)
    lock       : out std_logic;
    lock_buf   : in  natural range 0 to 2;
    -- results
    boxes      : out box_array_t;
    num_boxes  : out natural range 0 to MAX_BOXES;
    boxes_upd  : out std_logic;                  -- pulse when boxes change
    busy       : out std_logic;
    last_cycles: out unsigned(31 downto 0);      -- duration of the last inference
    -- SRAM port
    m_req   : out std_logic;
    m_we    : out std_logic;
    m_addr  : out sram_addr_t;
    m_wdata : out byte_t;
    m_ack   : in  std_logic;
    m_rdata : in  byte_t;
    dbg_layer_done : out std_logic;
    dbg_layer      : out natural range 0 to 63
  );
end entity;

architecture rtl of nn_top is
  type state_t is (S_IDLE, S_LOCK, S_LOAD, S_RUN, S_POST);
  signal state : state_t := S_IDLE;
  signal lock_r : std_logic := '0';
  signal wait_c : natural range 0 to 3 := 0;
  signal ld_start, ld_done, en_start, en_done, pp_start, pp_done : std_logic := '0';
  signal ld_req, ld_we, en_req, en_we, pp_req : std_logic;
  signal ld_addr, en_addr, pp_addr : sram_addr_t;
  signal ld_wd, en_wd : byte_t;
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

  -- port mux
  m_req   <= ld_req  when state = S_LOAD else en_req  when state = S_RUN else
             pp_req  when state = S_POST else '0';
  m_we    <= ld_we   when state = S_LOAD else en_we   when state = S_RUN else '0';
  m_addr  <= ld_addr when state = S_LOAD else en_addr when state = S_RUN else pp_addr;
  m_wdata <= ld_wd   when state = S_LOAD else en_wd;

  u_load : entity work.nn_input_loader
    port map (clk => clk, rst => rst, start => ld_start, busy => open, done => ld_done,
              src_buf => lock_buf,
              m_req => ld_req, m_we => ld_we, m_addr => ld_addr, m_wdata => ld_wd,
              m_ack => m_ack, m_rdata => m_rdata);

  u_eng : entity work.nn_engine
    port map (clk => clk, rst => rst, start => en_start, busy => open, done => en_done,
              m_req => en_req, m_we => en_we, m_addr => en_addr, m_wdata => en_wd,
              m_ack => m_ack, m_rdata => m_rdata,
              dbg_layer_done => dbg_layer_done, dbg_layer => dbg_layer);

  u_post : entity work.postproc
    port map (clk => clk, rst => rst, start => pp_start, busy => open, done => pp_done,
              boxes => pp_boxes, num_boxes => pp_n,
              m_req => pp_req, m_addr => pp_addr, m_ack => m_ack, m_rdata => m_rdata);

  process(clk)
  begin
    if rising_edge(clk) then
      ld_start <= '0'; en_start <= '0'; pp_start <= '0'; upd_r <= '0';
      cyc <= cyc + 1;
      if rst = '1' then
        state <= S_IDLE;
        lock_r <= '0';
        boxes_r <= (others => BOX_NONE);
        n_r <= 0;
      else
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
              ld_start <= '1';
              state <= S_LOAD;
            else
              wait_c <= wait_c + 1;
            end if;
          when S_LOAD =>
            if ld_done = '1' then
              lock_r <= '0';                       -- frame copied, release it
              en_start <= '1';
              state <= S_RUN;
            end if;
          when S_RUN =>
            if en_done = '1' then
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
