-- Post-processing unit test: rebuild the final SRAM state from the golden
-- layer outputs (written in layer order, exactly like the engine), run
-- postproc and compare the boxes with boxes.txt.  Runs in about a second.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.fpga_pkg.all;
use work.nn_pkg.all;
use work.nn_config_pkg.all;
use work.sram_mem_inst.all;

entity tb_post is
  generic (VEC : string := "../vectors/face_left06");
end entity;

architecture sim of tb_post is
  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal start, done : std_logic := '0';
  signal p_req, p_we, p_ack : std_logic_vector(NUM_SRAM_PORTS-1 downto 0) := (others => '0');
  signal p_addr : sram_addr_array_t(0 to NUM_SRAM_PORTS-1) := (others => (others => '0'));
  signal p_wdata : byte_array_t(0 to NUM_SRAM_PORTS-1) := (others => (others => '0'));
  signal rdata, dq_o, dq_i : byte_t;
  signal dq_oe, ce_n, oe_n, we_n : std_logic;
  signal sa : sram_addr_t;
  signal dq : std_logic_vector(7 downto 0);
  signal boxes : box_array_t;
  signal nbox : natural range 0 to MAX_BOXES;
  signal finished : boolean := false;

  procedure load(fname : string; base, n : natural) is
    file f : text;
    variable l : line;
    variable v : std_logic_vector(7 downto 0);
  begin
    file_open(f, fname, read_mode);
    for i in 0 to n-1 loop
      readline(f, l);
      hread(l, v);
      MEM.write(base + i, v);
    end loop;
    file_close(f);
  end procedure;
begin
  clk <= not clk after 6.666666667 ns when not finished;   -- 75 MHz

  u_sram_model : entity work.sram_model
    port map (addr => sa, dq => dq, ce_n => ce_n, oe_n => oe_n, we_n => we_n);
  dq <= dq_o after 1 ns when dq_oe = '1' else (others => 'Z');
  dq_i <= dq;
  u_ctrl : entity work.sram_ctrl
    port map (clk => clk, rst => rst, p_req => p_req, p_we => p_we, p_addr => p_addr,
              p_wdata => p_wdata, p_ack => p_ack, rdata => rdata,
              sram_addr => sa, sram_dq_o => dq_o, sram_dq_i => dq_i, sram_dq_oe => dq_oe,
              sram_ce_n => ce_n, sram_oe_n => oe_n, sram_we_n => we_n);

  u_dut : entity work.postproc
    port map (clk => clk, rst => rst, start => start, busy => open, done => done,
              boxes => boxes, num_boxes => nbox,
              m_req => p_req(PORT_NN), m_addr => p_addr(PORT_NN),
              m_ack => p_ack(PORT_NN), m_rdata => rdata);

  process
    variable cfg : layer_cfg_t;
    variable idx : string(1 to 2);
    file f : text;
    variable l : line;
    variable slot, valid, x1, y1, x2, y2, sc : integer;
    variable bad : natural := 0;
  begin
    for i in 0 to NUM_LAYERS-1 loop
      cfg := LAYERS(i);
      if i < 10 then idx := "0" & integer'image(i); else idx := integer'image(i); end if;
      load(VEC & "/layer_" & idx & ".hex", cfg.out_base, cfg.h_out * 2**cfg.lw_out * 2**cfg.lc_out);
    end loop;
    wait for 50 ns;
    wait until rising_edge(clk);
    rst <= '0';
    wait until rising_edge(clk);
    start <= '1';
    wait until rising_edge(clk);
    start <= '0';
    wait until rising_edge(clk) and done = '1';
    wait until rising_edge(clk);

    file_open(f, VEC & "/boxes.txt", read_mode);
    readline(f, l);
    for i in 0 to MAX_BOXES-1 loop
      readline(f, l);
      read(l, slot); read(l, valid); read(l, x1); read(l, y1); read(l, x2); read(l, y2); read(l, sc);
      if valid = 1 then
        if boxes(i).valid /= '1' or to_integer(boxes(i).x1) /= x1*5 or
           to_integer(boxes(i).y1) /= y1*5 or to_integer(boxes(i).x2) /= x2*5+4 or
           to_integer(boxes(i).y2) /= y2*5+4 then
          report "box " & integer'image(i) & " mismatch: got (" &
                 integer'image(to_integer(boxes(i).x1)) & "," & integer'image(to_integer(boxes(i).y1)) & ")-(" &
                 integer'image(to_integer(boxes(i).x2)) & "," & integer'image(to_integer(boxes(i).y2)) & ")"
                 severity warning;
          bad := bad + 1;
        else
          report "box " & integer'image(i) & " OK: (" & integer'image(x1*5) & "," &
                 integer'image(y1*5) & ")-(" & integer'image(x2*5+4) & "," & integer'image(y2*5+4) & ")";
        end if;
      elsif boxes(i).valid /= '0' then
        report "box " & integer'image(i) & " should be empty" severity warning;
        bad := bad + 1;
      end if;
    end loop;
    file_close(f);
    report "postproc took " & time'image(now) & ", " & integer'image(nbox) & " boxes";
    if bad = 0 then
      report "TB_POST PASS";
    else
      report "TB_POST FAIL: " & integer'image(bad) severity error;
    end if;
    finished <= true;
    std.env.finish;
  end process;
end architecture;
