library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.fpga_pkg.all;
use work.tnn_pkg.all;
use work.layer_cfg_pkg.all;


entity tyson_nn is
    port(
        clk: in std_logic;
        rst: in std_logic;
        start: in std_logic;
        busy: out std_logic:='0';
        done: out std_logic:='0';
        PixelCounter: out unsigned(FMAP_ADDR_W-1 downto 0) := (others=>'0');  -- debug: last RAM write address

        -- debug outputs for the testbench (leave 'open' when nn is used in the top level)
        --dbg_layer: out natural range 0 to N_OPS-1;                -- layer the sequencer is on
        --dbg_eng_done: out std_logic;                              -- conv engine done (one layer)
        --dbg_copy_done: out std_logic;                             -- image copy done
        --dbg_wr_en: out std_logic;                                 -- fmap RAM write enable
        --dbg_wr_addr: out unsigned(FMAP_ADDR_W-1 downto 0);        -- fmap RAM write address
        --dbg_wr_data: out word_t;                                  -- fmap RAM write data

        -- head output stream: one word per output cell, during the head layers
        head_valid : out std_logic := '0';                        -- 1 for one cycle per word
        head_data  : out word_t := (others => '0');               -- lanes: 0 cls, 1 obj, 2-5 bbox, 6-7 unused
        head_scale : out unsigned(1 downto 0) := (others => '0'); -- 0 = stride 8, 1 = stride 16, 2 = stride 32
        head_cell  : out unsigned(7 downto 0) := (others => '0'); -- cell index = row * W + col (0..191)

        -- camera frame input (replaces the file reader in copyEngine)
        load_done  : out std_logic := '0';                        -- 1 cycle: frame copied, SRAM no longer needed
        src_buf    : in  natural range 0 to 2;                    -- frame buffer to read
        m_req      : out std_logic;
        m_addr     : out sram_addr_t;
        m_ack      : in  std_logic;
        m_rdata    : in  byte_t;

        -- fmap RAM write port, for the testbench (leave open)
        dbg_wr_en   : out std_logic;
        dbg_wr_addr : out unsigned(FMAP_ADDR_W-1 downto 0);
        dbg_wr_data : out word_t
    );
end entity tyson_nn;

architecture arch of tyson_nn is

-- input image region in the fmap RAM. Must not overlap the stem output (layer 0: out_addr 0, 6144 words)
constant IN_BASE: natural := 6144;

component ROMWrapper is
    port(
        -- inputs
        clk: in std_logic;
        rst: in std_logic; -- synchronous reset
        w_addr: in unsigned(12 downto 0); -- weight address
        w_rd: in std_logic; -- if we actually want to read it

        b_addr: in unsigned(10 downto 0); -- bias address
        b_rd: in std_logic; -- if we actually want to read it

        -- outputs
        w_data: out std_logic_vector(63 downto 0); -- 64 bits weight data (8 8-bit weights)
        w_valid: out std_logic; -- if we should actually read weight data

        b_data: out std_logic_vector(63 downto 0); -- 64 bit bias data
        b_valid: out std_logic -- if we should actually read bias data
    );
end component;

-- copyEngine (file reader) replaced by tyson_loader (SRAM)

component Ram is
    port(
        clk: in std_logic;
        wrt_en: in std_logic;
        wrt_addr: in unsigned(FMAP_ADDR_W-1 downto 0);
        wrt_data: in word_t;
        rd_addr: in unsigned(FMAP_ADDR_W-1 downto 0);
        rd_data: out word_t
    );
end component;

component sequencer is
    generic(
        IN_BASE : natural := 6144
    );
    port(
        clk: in std_logic;
        rst: in std_logic;
        start: in std_logic;
        done: out std_logic;
        eng_start: out std_logic;
        eng_busy: in std_logic;
        eng_done: in std_logic;
        layerData: out layer_cfg_t;
        layer_idx: out natural range 0 to N_OPS-1
    );
end component;

component convEngine is
    port(
        clk: in std_logic;
        rst: in std_logic;
        start: in std_logic;
        busy: out std_logic;
        done: out std_logic;
        layerData: in layer_cfg_t;
        wr_data: out word_t;
        wr_addr: out unsigned(FMAP_ADDR_W-1 downto 0);
        rd_addr: out unsigned(FMAP_ADDR_W-1 downto 0);
        rd_data: in word_t;
        wr_valid: out std_logic;
        b_addr: out unsigned(10 downto 0);
        b_rd: out std_logic;
        b_data: in word_t;
        b_valid: in std_logic;
        w_addr: out unsigned(12 downto 0);
        w_rd: out std_logic;
        w_data: in std_logic_vector(63 downto 0);
        w_valid: in std_logic
    );
end component;

-- FSM
type NNStagesFSM is (IDLE, LOAD_PX_DATA, RUN_LAYERS, NNEnd);
signal NNStage: NNStagesFSM:= IDLE;

-- Copy Engine Signals
signal startCopy: std_logic:='0';
signal copyDone: std_logic:='0';
signal pixelData: word_t;
signal copyEngineAddr: unsigned(FMAP_ADDR_W-1 downto 0);
signal CopyEngineValid: std_logic:='0';

-- registered copy-engine write (goes to the RAM through the mux below)
signal copy_wr_en: std_logic:='0';
signal copy_wr_addr: unsigned(FMAP_ADDR_W-1 downto 0):=(others=>'0');
signal copy_wr_data: word_t:=(others=>'0');

-- Sequencer Signals
signal startSeq: std_logic:='0';
signal seqDone: std_logic:='0';
signal layerIdx: natural range 0 to N_OPS-1;
signal cfg: layer_cfg_t;

-- Conv Engine Signals
signal engStart: std_logic;
signal engBusy: std_logic;
signal engDone: std_logic;
signal eng_wr_data: word_t;
signal eng_wr_addr: unsigned(FMAP_ADDR_W-1 downto 0);
signal eng_wr_valid: std_logic;
signal eng_rd_addr: unsigned(FMAP_ADDR_W-1 downto 0);

-- ROM Signals
signal ROM_w_addr: unsigned(12 downto 0):=to_unsigned(0, 13);
signal ROM_b_addr: unsigned(10 downto 0):=to_unsigned(0, 11);
signal ROM_w_rd: std_logic:='0';
signal ROM_b_rd: std_logic:='0';
signal ROM_weight_data: std_logic_vector(63 downto 0);
signal ROM_bias_data: std_logic_vector(63 downto 0);
signal ROM_w_valid: std_logic;
signal ROM_b_valid: std_logic;

-- RAM Signals
signal RAM_wrt_addr: unsigned(FMAP_ADDR_W-1 downto 0);
signal RAM_wrt_en: std_logic;
signal RAM_wrt_data: word_t;
signal RAM_rd_addr: unsigned(FMAP_ADDR_W-1 downto 0);
signal RAM_rd_data: word_t;

begin

wrapper: ROMWrapper port map(clk=>clk, rst=>rst, w_addr=>ROM_w_addr,
    w_rd=>ROM_w_rd, b_addr=>ROM_b_addr, b_rd=>ROM_b_rd, w_data=>ROM_weight_data, w_valid=>ROM_w_valid,
    b_data=>ROM_bias_data, b_valid=>ROM_b_valid);

copy_pixels: entity work.tyson_loader port map(clk => clk, rst=>rst, start => startCopy, done => copyDone,
    data=> pixelData, addr=>copyEngineAddr, valid=>CopyEngineValid,
    src_buf => src_buf, m_req => m_req, m_addr => m_addr, m_ack => m_ack, m_rdata => m_rdata);

fmap_ram: Ram port map (clk=>clk, wrt_en=>RAM_wrt_en, wrt_addr=>RAM_wrt_addr,
    wrt_data=>RAM_wrt_data, rd_addr=>RAM_rd_addr, rd_data=>RAM_rd_data);

layer_sequence: sequencer generic map(IN_BASE => IN_BASE)
    port map(clk=>clk, rst=>rst, start=>startSeq, done=>seqDone,
    eng_start=>engStart, eng_busy=>engBusy, eng_done=>engDone, layerData=>cfg, layer_idx=>layerIdx);

convolutionEngine: convEngine port map(clk=>clk, rst=>rst, start=>engStart, busy=>engBusy, done=>engDone,
    layerData=>cfg,
    wr_data=>eng_wr_data, wr_addr=>eng_wr_addr, rd_addr=>eng_rd_addr, rd_data=>RAM_rd_data, wr_valid=>eng_wr_valid,
    b_addr=>ROM_b_addr, b_rd=>ROM_b_rd, b_data=>ROM_bias_data, b_valid=>ROM_b_valid,
    w_addr=>ROM_w_addr, w_rd=>ROM_w_rd, w_data=>ROM_weight_data, w_valid=>ROM_w_valid);

-- RAM write port: copy engine while loading the image, conv engine otherwise
-- (they are never active at the same time)
RAM_wrt_en   <= copy_wr_en   when NNStage = LOAD_PX_DATA else eng_wr_valid;
RAM_wrt_addr <= copy_wr_addr when NNStage = LOAD_PX_DATA else eng_wr_addr;
RAM_wrt_data <= copy_wr_data when NNStage = LOAD_PX_DATA else eng_wr_data;

dbg_wr_en   <= RAM_wrt_en;
dbg_wr_addr <= RAM_wrt_addr;
dbg_wr_data <= RAM_wrt_data;

-- RAM read port: only the conv engine reads
RAM_rd_addr <= eng_rd_addr;

-- debug outputs
--dbg_layer     <= layerIdx;
--dbg_eng_done  <= engDone;
--dbg_copy_done <= copyDone;
--dbg_wr_en     <= RAM_wrt_en;
--dbg_wr_addr   <= RAM_wrt_addr;
--dbg_wr_data   <= RAM_wrt_data;

process(clk)
begin

    if rising_edge(clk) then
        startCopy <= '0';   -- 1-cycle pulses
        startSeq  <= '0';
        copy_wr_en <= '0';
        head_valid <= '0';
        load_done <= '0';

        case (NNStage) is
            when IDLE =>
                if (start='1') then
                    NNStage <= LOAD_PX_DATA;
                    done <= '0';
                    busy <= '1';
                    startCopy <= '1';
                end if;

            -- get pixel data (camera frame from SRAM)
            -- and store it in fmap ram at IN_BASE
            when LOAD_PX_DATA =>
                if (CopyEngineValid='1') then
                    copy_wr_addr <= copyEngineAddr + IN_BASE;
                    copy_wr_data <= pixelData;
                    copy_wr_en <= '1';
                    PixelCounter <= copyEngineAddr + IN_BASE;
                end if;

                -- startCopy='0': ignore a 'done' still held from the previous image
                if (copyDone='1' and startCopy='0') then
                    load_done <= '1';
                    NNStage <= RUN_LAYERS;
                    startSeq <= '1';
                end if;

            -- run all layers in LAYER_CFG
            when RUN_LAYERS =>
                if (eng_wr_valid='1') then
                    PixelCounter <= eng_wr_addr;
                end if;

                -- pass head-layer outputs on as they are written
                -- (head layers = the only DW3X3 layers with 8 output channels)
                if eng_wr_valid = '1' and cfg.op = OP_DW3X3 and cfg.c_out = 8 then
                    head_valid <= '1';
                    head_data  <= eng_wr_data;
                    head_cell  <= resize(eng_wr_addr - cfg.out_addr(FMAP_ADDR_W-1 downto 0), 8);
                    if cfg.w_out = 4 then
                        head_scale <= "10";     -- stride 32
                    elsif cfg.w_out = 8 then
                        head_scale <= "01";     -- stride 16
                    else
                        head_scale <= "00";     -- stride 8
                    end if;
                end if;

                -- startSeq='0': ignore a 'done' still held from the previous image
                if (seqDone='1' and startSeq='0') then
                    NNStage <= NNEnd;
                end if;

            when NNEnd =>
                done <= '1';
                busy <= '0';
                NNStage <= IDLE;

            when others =>
                null;
        end case;

        if (rst='1') then
            NNStage <= IDLE;
            done <= '0';
            busy <= '0';
            startCopy <= '0';
            startSeq <= '0';
            copy_wr_en <= '0';
            head_valid <= '0';
        end if;
    end if;

end process;

end arch;