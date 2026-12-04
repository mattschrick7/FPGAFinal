library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

package tnn_pkg is

    constant P: positive := 8;
    constant WORD_W: positive := 8 * P; -- 64
    subtype word_t   is std_logic_vector(WORD_W-1 downto 0);
    type lanes_t  is array (0 to P-1) of signed(7 downto 0);
    
    constant FMAP_DEPTH: positive := 12288;
    constant FMAP_ADDR_W: positive := 14; -- log base 2
    
    function unpack(w : word_t)  return lanes_t;
    function pack  (l : lanes_t) return word_t;

end package tnn_pkg;

package body tnn_pkg is
    function unpack(w : word_t) return lanes_t is
      variable l : lanes_t;
    begin
      for k in 0 to P-1 loop
        l(k) := signed(w(8*k+7 downto 8*k)); -- lane 0 = bits 7:0
      end loop;
      return l;
    end function;
    
    function pack(l : lanes_t) return word_t is
      variable w : word_t;
    begin
      for k in 0 to P-1 loop
        w(8*k+7 downto 8*k) := std_logic_vector(l(k));
      end loop;
      return w;
    end function;

end package body tnn_pkg;