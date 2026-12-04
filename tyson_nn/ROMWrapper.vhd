-- Small wrapper for reading weights and biases
-- Give it weight and bias address, and a few cycles later, it returns the data

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

entity ROMWrapper is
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
end entity ROMWrapper;

architecture arch of ROMWrapper is

-- weight BRAM
COMPONENT blk_mem_gen_0
  PORT (
    clka : IN STD_LOGIC;
    addra : IN STD_LOGIC_VECTOR(12 DOWNTO 0);
    douta : OUT STD_LOGIC_VECTOR(63 DOWNTO 0) 
  );
END COMPONENT;

-- bias BRAM
COMPONENT blk_mem_gen_1
  PORT (
    clka : IN STD_LOGIC;
    addra : IN STD_LOGIC_VECTOR(10 DOWNTO 0);
    douta : OUT STD_LOGIC_VECTOR(63 DOWNTO 0) 
  );
END COMPONENT;

-- internal signals

constant CYCLE_LATENCY: natural := 2;

signal w_rd_shr: std_logic_vector(CYCLE_LATENCY-1 downto 0):=(others=>'0');
signal b_rd_shr: std_logic_vector(CYCLE_LATENCY-1 downto 0):=(others=>'0');

begin

weight_values : blk_mem_gen_0
  PORT MAP (
    clka => clk,
    addra => std_logic_vector(w_addr),
    douta => w_data
  );
  
bias_values : blk_mem_gen_1
  PORT MAP (
    clka => clk,
    addra => std_logic_vector(b_addr),
    douta => b_data
  );
  
-- clocked process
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