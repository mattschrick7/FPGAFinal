library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use work.tnn_pkg.all;
use work.layer_cfg_pkg.all;

entity sequencer is
    generic(
        IN_BASE: natural:= 6144
    );
    port(
        clk: in std_logic;
        rst: in std_logic;
        start: in std_logic;
        done: out std_logic:='0';
        
        -- Conv-engine
        eng_start: out std_logic:='0';
        eng_busy: in std_logic;
        eng_done: in std_logic;
        layerData: out layer_cfg_t;
        layer_idx: out natural range 0 to N_OPS-1
    );
end sequencer;

architecture arch of sequencer is

type sequencerFSM_t is (S_IDLE, S_LOAD_CFG, S_START_ENG, S_WAIT_ACK, S_WAIT_DONE, S_NEXT, S_DONE);
signal sequencerFSM : sequencerFSM_t:=(S_IDLE);
signal layerNum : natural range 0 to N_OPS-1;


begin

process(clk)
variable c : layer_cfg_t;
begin

    layer_idx <= layerNum;

    if rising_edge(clk) then
        eng_start <= '0'; -- should only be on for one cycle
        
        case sequencerFSM is
        
            when S_IDLE =>
                if (start='1') then
                    sequencerFSM <= S_LOAD_CFG;
                    layerNum <= 0;
                    done <= '0';
                end if;
                
            when S_LOAD_CFG =>
                c := LAYER_CFG(layerNum);
                if (c.in_sel = IN_SEL_INPUT) then
                    c.in_addr := to_unsigned(IN_BASE, c.in_addr'length);
                end if;
                layerData <= c;
                sequencerFSM <= S_START_ENG;
                
            when S_START_ENG =>
                eng_start <= '1';
                sequencerFSM <= S_WAIT_ACK;
                
            when S_WAIT_ACK =>
                if (eng_busy='1') then
                    sequencerFSM <= S_WAIT_DONE;
                end if;
                
            when S_WAIT_DONE =>
                if (eng_done='1') then
                    sequencerFSM <= S_NEXT;
                end if;
            
            when S_NEXT =>
                if (layerNum = N_OPS-1) then
                    sequencerFSM <= S_DONE;
                else
                    layerNum <= layerNum + 1;
                    sequencerFSM <= S_LOAD_CFG;
                end if;
                
            when S_DONE =>
                done <= '1';
                sequencerFSM <= S_IDLE;
            
            when others =>
                null;
        end case;
        
        if (rst='1') then
            done <= '0';
            eng_start <= '0';
            sequencerFSM <= S_IDLE;
        end if;
    
    end if;

end process;

end arch;