-- Behavioural model of the IS61WV5128BLL-10 asynchronous SRAM.
-- Memory contents live in a protected shared variable (sram_mem_pkg.MEM) so
-- testbenches can preload and inspect it directly.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package sram_mem_pkg is
  type sram_mem_t is protected
    procedure write(addr : natural; v : std_logic_vector(7 downto 0));
    impure function read(addr : natural) return std_logic_vector;
  end protected;
end package;

package body sram_mem_pkg is
  type sram_mem_t is protected body
    type arr_t is array (0 to 2**19-1) of std_logic_vector(7 downto 0);
    variable m : arr_t := (others => (others => 'U'));
    procedure write(addr : natural; v : std_logic_vector(7 downto 0)) is
    begin
      m(addr) := v;
    end procedure;
    impure function read(addr : natural) return std_logic_vector is
    begin
      return m(addr);
    end function;
  end protected body;
end package body;

-- the one shared memory instance (separate package so the body is elaborated first)
use work.sram_mem_pkg.all;
package sram_mem_inst is
  shared variable MEM : sram_mem_t;
end package;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.sram_mem_inst.all;

entity sram_model is
  generic (T_AA : time := 10 ns);
  port (
    addr : in    std_logic_vector(18 downto 0);
    dq   : inout std_logic_vector(7 downto 0);
    ce_n, oe_n, we_n : in std_logic
  );
end entity;

architecture sim of sram_model is
begin
  -- read path: data goes X on any change, valid T_AA later
  process(addr, ce_n, oe_n, we_n)
  begin
    if ce_n = '0' and oe_n = '0' and we_n = '1' and not is_x(addr) then
      dq <= (others => 'X'), MEM.read(to_integer(unsigned(addr))) after T_AA;
    else
      dq <= (others => 'Z');
    end if;
  end process;

  -- write: latched at the rising edge of WE
  process(we_n)
  begin
    if rising_edge(we_n) and ce_n = '0' then
      assert not is_x(addr) report "SRAM write with X address" severity error;
      MEM.write(to_integer(unsigned(addr)), dq);
    end if;
  end process;

  process(addr)
  begin
    assert we_n /= '0' or now = 0 ns report "SRAM address changed while WE low" severity error;
  end process;
end architecture;
