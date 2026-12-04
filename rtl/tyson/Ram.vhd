-- RAM to write and store
-- Infers RAMB36 blocks
-- this should keep everything consecutive, so that no unneccessary BRAM is used.

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.tnn_pkg.all;

entity Ram is
    port(
        clk: in std_logic;
        wrt_en: in std_logic;
        wrt_addr: in unsigned(FMAP_ADDR_W-1 downto 0);
        wrt_data: in word_t;
        rd_addr: in unsigned(FMAP_ADDR_W-1 downto 0);
        rd_data: out word_t
    );
end Ram;

architecture arch of Ram is
    type ram_t is array (0 to FMAP_DEPTH-1) of word_t;
    signal ram : ram_t;
    attribute ram_style: string;
    attribute ram_style of ram: signal is "block"; -- this should force BRAM primitive
begin

process(clk)
begin
    if rising_edge(clk) then
        if (wrt_en='1') then
            ram(to_integer(wrt_addr)) <= wrt_data; -- writes to ram when wrt_en is high
        end if;
        rd_data <= ram(to_integer(rd_addr)); -- read always updates
    end if;
end process;

end arch;