library IEEE; use IEEE.std_logic_1164.all; use IEEE.numeric_std.all;
use work.tnn_pkg.all;
package rq_pkg is
    function rq_bias (w : word_t) return signed;
    function rq_m0   (w : word_t) return unsigned;
    function rq_shift(w : word_t) return unsigned;
    function rq_yzp  (w : word_t) return signed;
    function rq_xzp  (w : word_t) return signed;
end package;
package body rq_pkg is
    function rq_bias (w : word_t) return signed   is begin return signed  (w(23 downto 0));  end;
    function rq_m0   (w : word_t) return unsigned is begin return unsigned(w(41 downto 24)); end;
    function rq_shift(w : word_t) return unsigned is begin return unsigned(w(47 downto 42)); end;
    function rq_yzp  (w : word_t) return signed   is begin return signed  (w(55 downto 48)); end;
    function rq_xzp  (w : word_t) return signed   is begin return signed  (w(63 downto 56)); end;
end package body;