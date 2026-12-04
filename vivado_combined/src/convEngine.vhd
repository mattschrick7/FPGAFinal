library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.tnn_pkg.all;
use work.layer_cfg_pkg.all;
use work.rq_pkg.all;

entity convEngine is
    port(
        clk: in std_logic;
        rst: in std_logic;
        start: in std_logic;
        busy: out std_logic:='0';
        done: out std_logic:='0';
        layerData: in layer_cfg_t;
        
        -- fmap ram access
        wr_data: out word_t; -- data to store in RAM
        wr_addr: out unsigned(FMAP_ADDR_W-1 downto 0); -- address of RAM to store in
        rd_addr: out unsigned(FMAP_ADDR_W-1 downto 0):=(others=>'0'); -- address of RAM to read from
        rd_data: in word_t; -- data read from RAM
        wr_valid: out std_logic:='0'; -- 1 if data and address are valid
        
        -- bias/weight ROM
        b_addr: out unsigned(10 downto 0):=(others=>'0');
        b_rd: out std_logic:='0';
        b_data: in word_t;
        b_valid: in std_logic;
        
        w_addr: out unsigned(12 downto 0):=(others=>'0'); -- weight address
        w_rd: out std_logic:='0'; -- if we actually want to read it
        w_data: in std_logic_vector(63 downto 0); -- 64 bits weight data (8 8-bit weights)
        w_valid: in std_logic -- if we should actually read weight data
    );
end convEngine;

architecture arch of convEngine is

type convEngineFSM_t is (S_IDLE, S_SETUP, S_SETUP2, S_SETUP3, S_LOAD_BIAS, S_RUN, S_DRAIN, S_DONE);
signal convFSM: convEngineFSM_t:=(S_IDLE);

type tap_t is array (0 to 2, 0 to 2) of signed(FMAP_ADDR_W downto 0);
signal tap_off: tap_t := (others=>(others=>(others=>'0')));

signal cfg: layer_cfg_t;

type biasCacheEntry_t is array (0 to P-1) of word_t;
type biasCache_t is array (0 to 7) of biasCacheEntry_t;
signal biasCache: biasCache_t;
signal biasIssue: unsigned(6 downto 0):= (others=>'0');
signal biasRecv: unsigned(6 downto 0):= (others=>'0');

-- layer shape (integer copies of cfg)
signal h_in_i, w_in_i, h_out_i, w_out_i : natural range 0 to 255 := 0;
signal pad_i, stride_i                  : natural range 0 to 3   := 0;
signal kmax                             : natural range 0 to 2   := 0;
signal wpp, n_groups                    : natural range 0 to 8   := 0;
signal innerLen                         : natural range 0 to 255 := 0;

-- loop counters
signal y, x, y_c, x_c : natural range 0 to 255 := 0;
signal grp            : natural range 0 to 7   := 0;
signal ky, kx         : natural range 0 to 2   := 0;
signal ic, k          : natural range 0 to 255 := 0;

-- address steps
signal row_stride, x_step, y_step, b_row_stride : natural range 0 to 16383 := 0;

-- address pointers
signal pix_base, row_base, b_base, b_row : natural range 0 to 65535 := 0;
signal grp_wbase, wgt_base_i    : natural range 0 to 65535 := 0;

-- pipeline tag (travels with each issued read)
type tag_t is record
    valid : std_logic;
    first : std_logic;                 -- first step of an accumulation -> load bias
    last  : std_logic;                 -- last step -> requant + write
    pad   : std_logic;                 -- tap outside the map -> use x_zp
    lane  : natural range 0 to 7;      -- broadcast lane (1x1 / stem)
    grp   : natural range 0 to 7;      -- channel group (bias cache index)
end record;
constant TAG_NONE : tag_t := (valid => '0', first => '0', last => '0',
                              pad => '0', lane => 0, grp => 0);
signal tag_p0 : tag_t := TAG_NONE;
signal tag_p1 : tag_t := TAG_NONE;
signal tag_p2 : tag_t := TAG_NONE;

type lane9_t  is array (0 to P-1) of signed(8 downto 0);
type lane17_t is array (0 to P-1) of signed(16 downto 0);
type lane26_t is array (0 to P-1) of signed(25 downto 0);
type lane32_t is array (0 to P-1) of signed(31 downto 0);
type lane51_t is array (0 to P-1) of signed(50 downto 0);
type lane8_t  is array (0 to P-1) of signed(7 downto 0);
type sh_t     is array (0 to P-1) of natural range 0 to 63;

signal act_d : word_t := (others => '0');       -- rd_data delayed 1 cycle (RAM 1 vs ROM 2)

-- P3 operands
signal xs    : lane9_t  := (others => (others => '0'));
signal ws    : lane17_t := (others => (others => '0'));
signal tag_p3 : tag_t := TAG_NONE;
-- P4 products
signal prod  : lane26_t := (others => (others => '0'));
signal tag_p4 : tag_t := TAG_NONE;
-- P5 accumulators
signal acc   : lane32_t := (others => (others => '0'));
signal rq_in : lane32_t := (others => (others => '0'));
signal rq_v  : std_logic := '0';
signal rq_grp : natural range 0 to 7 := 0;
-- R1 requant multiply
signal rq_prod : lane51_t := (others => (others => '0'));
signal rq_sh   : sh_t := (others => 0);
signal r1_yzp  : lane8_t := (others => (others => '0'));
signal r1_v    : std_logic := '0';
-- R2 shift / round / saturate
signal y_out   : lanes_t := (others => (others => '0'));
signal r2_v    : std_logic := '0';
-- writeback
signal wr_ptr  : natural range 0 to 65535 := 0;

signal pipe_busy : std_logic;

function sat8(v : signed) return signed is
begin
    if    v > 127  then return to_signed( 127, 8);
    elsif v < -128 then return to_signed(-128, 8);
    else                return resize(v, 8);
    end if;
end function;



begin

pipe_busy <= tag_p0.valid or tag_p1.valid or tag_p2.valid or tag_p3.valid or tag_p4.valid or rq_v or r1_v or r2_v;

process(clk)
variable y_in, x_in : integer range -4 to 511;
variable is_pad     : std_logic;
variable a_addr     : integer range -32768 to 131071;
variable lane       : natural range 0 to 7;
variable last_k     : boolean;

begin

    if rising_edge(clk) then
        -- these signals should only be shut off unless specified otherwise
        b_rd <= '0';
        w_rd <= '0';
        tag_p0.valid <= '0';
    
        case convFSM is
        
            when S_IDLE =>
                if (start='1') then
                    busy <= '1';
                    done <= '0';
                    convFSM <= S_SETUP;
                    cfg <= layerData;
                end if;
            
            when S_SETUP =>
                -- integer copies of the layer shape
                h_in_i   <= to_integer(cfg.h_in);
                w_in_i   <= to_integer(cfg.w_in);
                h_out_i  <= to_integer(cfg.h_out);
                w_out_i  <= to_integer(cfg.w_out);
                pad_i    <= to_integer(cfg.pad);
                stride_i <= to_integer(cfg.stride);
                if (cfg.op = OP_MAXPOOL2) then
                    kmax <= 1;
                elsif (cfg.kernel = 0) then
                    kmax <= 0;
                else
                    kmax <= to_integer(cfg.kernel) - 1;
                end if;

                -- groups and inner loop length
                wpp      <= (to_integer(cfg.c_in)  + 7) / 8; -- /8 round upp
                n_groups <= (to_integer(cfg.c_out) + 7) / 8;
                if    cfg.op = OP_STEM_CONV then innerLen <= 27;
                elsif cfg.op = OP_CONV1X1   then innerLen <= to_integer(cfg.c_in);
                elsif cfg.op = OP_DW3X3     then innerLen <= 9;
                elsif cfg.op = OP_MAXPOOL2  then innerLen <= 4;
                else                             innerLen <= 2;   -- OP_UPSAMPLE_ADD
                end if;

                -- loop counters
                y <= 0; x <= 0; y_c <= 0; x_c <= 0;
                grp <= 0; ky <= 0; kx <= 0; ic <= 0; k <= 0;

                -- pointers
                pix_base   <= to_integer(cfg.in_addr);
                row_base   <= to_integer(cfg.in_addr);
                b_base     <= to_integer(cfg.in2_addr);
                b_row      <= to_integer(cfg.in2_addr);
                wgt_base_i <= to_integer(cfg.wgt_base);
                grp_wbase  <= to_integer(cfg.wgt_base);
                biasIssue  <= (others => '0');
                biasRecv   <= (others => '0');

                convFSM <= S_SETUP2;
            
            when S_SETUP2 =>
                if (cfg.op = OP_STEM_CONV) then
                    row_stride <= w_in_i/2;
                    x_step <= 1;
                else
                    row_stride <= w_in_i * wpp;
                    x_step <= stride_i * wpp;
                end if;
                convFSM <= S_SETUP3;
            
            when S_SETUP3 =>
                y_step <= stride_i * row_stride;
                b_row_stride <= row_stride/2;
                
                for ky_i in 0 to 2 loop
                    for kx_i in 0 to 2 loop
                        if (cfg.op = OP_STEM_CONV) then
                            if (kx_i = 0) then
                                tap_off(ky_i, kx_i) <=  to_signed((ky_i-1)*row_stride-1, FMAP_ADDR_W+1);
                            else
                                tap_off(ky_i, kx_i) <=  to_signed((ky_i-1)*row_stride, FMAP_ADDR_W+1);
                            end if;
                        else
                            tap_off(ky_i, kx_i) <= to_signed((ky_i-pad_i)*row_stride + (kx_i-pad_i)*wpp, FMAP_ADDR_W+1);
                        end if;
                    end loop;
                end loop;
                
                if (cfg.n_bias=0) then
                    convFSM <= S_RUN;
                else
                    convFSM <= S_LOAD_BIAS;
                    
                end if;
                
            when S_LOAD_BIAS =>
                -- issue bias data
                if (biasIssue < cfg.n_bias) then
                    b_addr <= resize(cfg.bias_base+biasIssue, b_addr'length);
                    b_rd <= '1';
                    biasIssue <= biasIssue + 1;
                end if;
                
                -- receive bias data
                if (b_valid='1') then
                    biasCache(to_integer(biasRecv(5 downto 3)))(to_integer(biasRecv(2 downto 0))) <= b_data;
                    biasRecv <= biasRecv + 1;
                    if (biasRecv = cfg.n_bias-1) then -- last word received
                        convFSM <= S_RUN;
                    end if;
                end if;
                
            when S_RUN =>
                y_in := y_c + ky - pad_i;
                x_in := x_c + kx - pad_i;
                if (y_in<0 or y_in>=h_in_i or x_in<0 or x_in>=w_in_i) then
                    is_pad := '1';
                else
                    is_pad := '0';
                end if;
                
                lane := 0;
                if (cfg.op = OP_CONV1X1) then
                    a_addr := pix_base + ic/8;
                    lane := ic mod 8;
                elsif (cfg.op = OP_STEM_CONV) then
                    a_addr := pix_base + to_integer(tap_off(ky,kx));
                    if (kx=1) then
                        lane := ic;
                    else
                        lane := 4 + ic;
                    end if;
                elsif (cfg.op = OP_UPSAMPLE_ADD) then
                    if(k=0) then
                        a_addr := pix_base + grp;
                    else
                        a_addr := b_base + grp;
                    end if;
                else
                    a_addr := pix_base + to_integer(tap_off(ky, kx)) + grp;
                end if;
                
                if is_pad='0' then
                    rd_addr <= to_unsigned(a_addr, FMAP_ADDR_W);
                end if;
                
                if (cfg.op=OP_CONV1X1 or cfg.op=OP_DW3X3 or cfg.op=OP_STEM_CONV) then
                    w_addr <= to_unsigned(grp_wbase+k, w_addr'length);
                    w_rd <= '1';
                end if;
                
                last_k := (k = innerLen-1);
                
                -- pipeline tag
                tag_p0.valid <= '1';
                if (k=0) then
                    tag_p0.first <= '1';
                else
                    tag_p0.first <= '0';
                end if;
                if (last_k) then
                    tag_p0.last <= '1';
                else
                    tag_p0.last <= '0';
                end if;
                tag_p0.pad <= is_pad;
                tag_p0.lane <= lane;
                tag_p0.grp <= grp;
                
                --advance counters
                if(not last_k) then
                    k <= k + 1;
                    if (cfg.op = OP_CONV1X1) then
                        ic <= ic + 1;
                    elsif (cfg.op = OP_STEM_CONV) then
                        if (ic=2) then
                            ic <= 0;
                            if (kx=2) then
                                kx <= 0;
                                ky <= ky + 1;
                            else
                                kx <= kx + 1;
                            end if;
                        else
                            ic <= ic + 1;
                        end if;
                    elsif (cfg.op=OP_DW3X3 or cfg.op=OP_MAXPOOL2) then
                        if (kx = kmax) then
                            kx <= 0;
                            ky <= ky + 1;
                        else
                            kx <= kx + 1;
                        end if;
                    end if; -- UPSAMPLE_MAX only has k increase
                
                -- inner loop done
                else
                    k <= 0;
                    ic <= 0;
                    kx <= 0;
                    ky <= 0;
                    
                    -- next channel group
                    if (grp /= n_groups-1) then
                        grp <= grp + 1;
                        grp_wbase <= grp_wbase + innerLen;
                    
                    -- next output pixel
                    else
                        grp <= 0;
                        grp_wbase <= wgt_base_i;
                        
                        -- same row
                        if (x /= w_out_i-1) then
                            x <= x + 1;
                            x_c <= x_c + stride_i;
                            pix_base <= pix_base + x_step;
                            if (x mod 2 = 1) then
                                b_base <= b_base + wpp;
                            end if;
                            
                        -- next row
                        else
                            x <= 0;
                            x_c <= 0;
                            
                            if (y=h_out_i-1) then
                                convFSM <= S_DRAIN;
                            else
                                y <= y+1;
                                y_c <= y_c + stride_i;
                                row_base <= row_base + y_step;
                                pix_base <= row_base + y_step;
                                
                                if (y mod 2 = 1) then
                                    b_row <= b_row + b_row_stride;
                                    b_base <= b_row + b_row_stride;
                                else
                                    b_base <= b_row;
                                end if;
                            end if;
                        end if;
                    end if;
                end if;
            
            when S_DRAIN =>
                if (pipe_busy='0') then
                    convFSM <= S_DONE;
                end if;
                
            when S_DONE =>
                done <= '1';
                busy <= '0';
                convFSM <= S_IDLE;

            when others =>
                null;
        end case;
        
        if (rst='1') then
            convFSM <= S_IDLE;
            done <= '0';
            busy <= '0';
            tag_p0.valid <= '0';
        end if;
    end if;
end process;

-- conv pipeline
-- delay -> operands -> multiply -> accumulate -> requant -> write

process(clk)
variable x8    : signed(7 downto 0);
variable zp    : signed(7 downto 0);
variable sum   : signed(31 downto 0);
variable m0    : unsigned(17 downto 0);
variable sh    : natural range 0 to 63;
variable rnd   : signed(50 downto 0);
variable v     : signed(50 downto 0);
begin

    if rising_edge(clk) then
    
        -- delay, sync w_data to p_3
        tag_p1 <= tag_p0;
        tag_p2 <= tag_p1;
        act_d <= rd_data;
    
        -- xs - activation minus zero point
        -- ws - weight / add multiplier / 1 for maxpool
        tag_p3 <= tag_p2;
        for l in 0 to P-1 loop
            if (cfg.op = OP_CONV1X1 or cfg.op = OP_STEM_CONV) then
                x8 := unpack(act_d)(tag_p2.lane); -- broadcast (lane mux; same as the variable slice, which GHDL synthesis rejects)
            else
                x8 := signed(act_d(8*l+7 downto 8*l)); -- lane-wise
            end if;
            
            if (cfg.op = OP_MAXPOOL2) then
                xs(l) <= resize(x8, 9);
                ws(l) <= to_signed(1, 17);
            elsif (cfg.op = OP_UPSAMPLE_ADD) then
                if (tag_p2.first='1') then
                    xs(l) <= resize(x8, 9) - resize(cfg.add_zp1, 9);
                    ws(l) <= signed('0' & cfg.add_m1);
                else
                    xs(l) <= resize(x8, 9) - resize(cfg.add_zp2, 9);
                    ws(l) <= signed('0' & cfg.add_m2);
                end if;
            else
                if (cfg.op = OP_DW3X3) then
                    zp := rq_xzp(biasCache(tag_p2.grp)(l));
                else
                    zp := cfg.x_zp;
                end if;
                
                if (tag_p2.pad = '1') then
                    xs(l) <= (others => '0');
                else
                    xs(l) <= resize(x8, 9) - resize(zp, 9);
                end if;
                ws(l) <= resize(signed(w_data(8*l+7 downto 8*l)), 17);
            
            end if;
        end loop;
        
        -- p4
        -- multiply 9x17 bits -> 26 bits, one DSP per lane (hopefully0
        tag_p4 <= tag_p3;
        for l in 0 to P-1 loop
            prod(l) <= xs(l) * ws(l);
        end loop;
        
        -- p5
        -- accumulate
        rq_v <= '0';
        if (tag_p4.valid='1') then
            for l in 0 to P-1 loop
                if (cfg.op = OP_MAXPOOL2) then
                    if (tag_p4.first = '1' or resize(prod(l), 32) > acc(l)) then
                        sum := resize(prod(l), 32);
                    else
                        sum := acc(l);
                    end if;
                else
                    if (tag_p4.first = '1') then
                        if (cfg.op = OP_UPSAMPLE_ADD) then
                            sum := resize(prod(l), 32);
                        else
                            sum := resize(rq_bias(biasCache(tag_p4.grp)(l)), 32) + resize(prod(l), 32);
                        end if;
                    else
                        sum := acc(l) + resize(prod(l), 32);
                    end if;
                end if;
                acc(l) <= sum;
                if (tag_p4.last='1') then
                    rq_in(l) <= sum;
                end if;
            end loop;
            if (tag_p4.last='1') then
                rq_v <= '1';
                rq_grp <= tag_p4.grp;
            end if;
        end if;
        
        -- r1
        -- requant multiply acc * M0
        r1_v <= rq_v;
        for l in 0 to P-1 loop
            if (cfg.op = OP_UPSAMPLE_ADD) then
                m0 := to_unsigned(1, 18);
                sh := to_integer(cfg.add_shift);
                r1_yzp(l) <= cfg.y_zp;
            elsif (cfg.op = OP_MAXPOOL2) then
                m0 := to_unsigned(1, 18);
                sh := 0;
                r1_yzp(l) <= (others=>'0');
            else
                m0 := rq_m0(biasCache(rq_grp)(l));
                sh := to_integer(rq_shift(biasCache(rq_grp)(l)));
                r1_yzp(l) <= rq_yzp(biasCache(rq_grp)(l));
            end if;
            rq_prod(l) <= rq_in(l) * signed('0' & m0);
            rq_sh(l) <= sh;
        end loop;
        
        -- r2
        -- round, shift, add y_zp, saturate to int8
        r2_v <= r1_v;
        for l in 0 to P-1 loop
            if (rq_sh(l)=0) then
                rnd := (others=>'0');
            else
                rnd := shift_left(to_signed(1, 51), rq_sh(l)-1);
            end if;
            v := shift_right(rq_prod(l) + rnd, rq_sh(l)) + resize(r1_yzp(l), 51);
            y_out(l) <= sat8(v);
        end loop;
        
        -- W
        -- pack 8 lanes and write
        wr_valid <= '0';
        if (convFSM = S_SETUP) then
            wr_ptr <= to_integer(cfg.out_addr);
        elsif (r2_v = '1') then
            wr_data <= pack(y_out);
            wr_addr <= to_unsigned(wr_ptr, FMAP_ADDR_W);
            wr_valid <= '1';
            wr_ptr <= wr_ptr + 1;
        end if;
        
        if (rst='1') then
            tag_p1.valid<='0';
            tag_p2.valid<='0';
            tag_p3.valid<='0';
            tag_p4.valid<='0';
            rq_v <= '0';
            r1_v <= '0';
            r2_v <= '0';
            wr_valid <= '0';
        end if;
        
    end if;

end process;

end arch;