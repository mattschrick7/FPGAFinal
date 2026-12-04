-- Weight and bias/requant ROMs for Tyson's NN engine.
-- The Vivado Block Memory Generator IPs (blk_mem_gen_0/1, loaded from
-- weights.coe and bias_rq.coe) are replaced by inferred block ROMs with the
-- same contents (gen/tyson_rom_pkg.vhd, made from the .coe files by
-- python/export_tyson.py) and the same 2-cycle read latency, so no IP is
-- needed and the design simulates in GHDL.
library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.tyson_rom_pkg.all;

entity ROMWrapper is
    port(
        clk: in std_logic;
        rst: in std_logic; -- synchronous reset
        w_addr: in unsigned(12 downto 0); -- weight address
        w_rd: in std_logic;
        b_addr: in unsigned(10 downto 0); -- bias address
        b_rd: in std_logic;
        w_data: out std_logic_vector(63 downto 0); -- 8 weights
        w_valid: out std_logic;
        b_data: out std_logic_vector(63 downto 0); -- bias/requant word
        b_valid: out std_logic
    );
end entity ROMWrapper;

architecture arch of ROMWrapper is
    constant CYCLE_LATENCY: natural := 2;
    signal w_rd_shr: std_logic_vector(CYCLE_LATENCY-1 downto 0) := (others=>'0');
    signal b_rd_shr: std_logic_vector(CYCLE_LATENCY-1 downto 0) := (others=>'0');
    signal w_q1, w_q2, b_q1, b_q2 : std_logic_vector(63 downto 0) := (others=>'0');
begin

-- block ROM read: address -> RAM output latch -> output register (2 cycles,
-- like the IP with its primitive output register enabled)
process(clk)
begin
    if rising_edge(clk) then
        w_q1 <= WGT_ROM(to_integer(w_addr));     -- ROM is padded to 2^13 words
        w_q2 <= w_q1;
        b_q1 <= BIAS_ROM(to_integer(b_addr));    -- ROM is padded to 2^11 words
        b_q2 <= b_q1;
    end if;
end process;
w_data <= w_q2;
b_data <= b_q2;

process(clk)
begin
    if rising_edge(clk) then
        w_rd_shr <= w_rd_shr(CYCLE_LATENCY-2 downto 0) & w_rd;
        b_rd_shr <= b_rd_shr(CYCLE_LATENCY-2 downto 0) & b_rd;
        if (rst='1') then
            w_rd_shr <= (others=>'0');
            b_rd_shr <= (others=>'0');
        end if;
    end if;
end process;

w_valid <= w_rd_shr(CYCLE_LATENCY-1);
b_valid <= b_rd_shr(CYCLE_LATENCY-1);

end arch;
