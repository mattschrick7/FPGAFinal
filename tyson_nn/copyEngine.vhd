-- copies pixel data to the first 128*96/2 addresses of the fmap ram
-- 2 pixels per address
-- row major order

-- 0 R1 G1 B1 0 R0 G0 B0
-- values stored as pixel - 128

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.nn_pkg.all;

entity copyEngine is
    port(
        clk: in std_logic;
        rst: in std_logic;
        start: in std_logic;
        done: out std_logic;
        data: out word_t; -- data to store in RAM
        addr: out unsigned(FMAP_ADDR_W-1 downto 0); -- address of RAM to store in
        valid: out std_logic -- 1 if data and address are valid
    );
end copyEngine;

architecture arch of copyEngine is

component fileRead is
    port(
        clk: in std_logic;
        rd: in std_logic;
        close: in std_logic;
        o_px: out std_logic_vector(7 downto 0)
    );
end component;

-- FSM
type copyFSM_t is (S_IDLE, S_READ, S_WRITE, S_DONE);
signal copyFSM: copyFSM_t:=S_IDLE;

-- read from file
signal rd: std_logic:='0';
signal close: std_logic:='0';
signal px: std_logic_vector(7 downto 0):=(others=>'0');

signal twoPixels: lanes_t;
signal colorCount: natural range 0 to 7:=0;
signal wordCount: natural range 0 to 6144:= 0;

signal pxValid: std_logic:='0';

begin
    
read: fileRead port map(clk=>clk, rd=>rd, close=>close, o_px=>px);


process(clk)
begin
    if rising_edge(clk) then
        pxValid <= rd;
    
        case copyFSM is
            when S_IDLE =>
                if (start='1') then
                    copyFSM <= S_READ;
                    done <= '0';
                    wordCount <= 0;
                    colorCount <= 0;
                    rd <= '1';
                end if;
                twoPixels <= (others=>(others=>'0'));
                
            when S_READ =>
                valid <= '0';
                if (pxValid='1') then
                    twoPixels(colorCount + colorCount/3) <= signed(not px(7) & px(6 downto 0));
                    if (colorCount = 4) then
                        rd <= '0';
                    end if;
                    if (colorCount = 5) then
                        copyFSM <= S_WRITE;
                        colorCount <= 0;
                    else 
                        colorCount <= colorCount + 1;
                    end if;
                end if;
                
                
            when S_WRITE =>
                data <= pack(twoPixels);
                addr <= to_unsigned(wordCount, FMAP_ADDR_W);
                valid <= '1';
                colorCount <= 0;
                
                if (wordCount = 6143) then
                    copyFSM <= S_DONE;
                else
                    copyFSM <= S_READ;
                    rd <= '1';
                    wordCount <= wordCount + 1;
                end if;
                
            when S_DONE =>
                valid <= '0';
                done <= '1';
                copyFSM <= S_IDLE;
            
            when others=>
                null;
        end case;
        
        if (rst='1') then
            copyFSM <= S_IDLE;
            rd <= '0';
            valid <= '0';
            done <= '0';
            wordCount <= 0;
            colorCount <= 0;
        end if;
    end if;

end process;

end arch;