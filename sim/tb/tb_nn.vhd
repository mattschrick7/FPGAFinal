-- End-to-end NN testbench: RGB565 frame in SRAM -> nn_top (loader, engine,
-- post-processing) -> boxes. After every layer the output tensor in SRAM is
-- compared byte-for-byte with python/export_vhdl.py's golden vectors.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.fpga_pkg.all;
use work.nn_pkg.all;
use work.nn_config_pkg.all;
use work.sram_mem_inst.all;

entity tb_nn is
  generic (VEC : string := "../vectors/face_left06");
end entity;

architecture sim of tb_nn is
  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal p_req, p_we, p_ack : std_logic_vector(NUM_SRAM_PORTS-1 downto 0) := (others => '0');
  signal p_addr : sram_addr_array_t(0 to NUM_SRAM_PORTS-1) := (others => (others => '0'));
  signal p_wdata : byte_array_t(0 to NUM_SRAM_PORTS-1) := (others => (others => '0'));
  signal rdata, dq_o, dq_i : byte_t;
  signal dq_oe, ce_n, oe_n, we_n : std_logic;
  signal sa : sram_addr_t;
  signal dq : std_logic_vector(7 downto 0);
  signal boxes : box_array_t;
  signal nbox : natural range 0 to MAX_BOXES;
  signal upd, lock, ldone : std_logic;
  signal lidx : natural range 0 to 63;
  signal cycles : unsigned(31 downto 0);
  signal finished : boolean := false;
  signal err_layers : natural := 0;
  signal layers_seen : natural := 0;

  -- compare SRAM[base .. base+n) with a hex file; return mismatch count
  impure function check(fname : string; base, n : natural; tag : string) return natural is
    file f : text;
    variable l : line;
    variable v : std_logic_vector(7 downto 0);
    variable st : file_open_status;
    variable bad : natural := 0;
    variable got : std_logic_vector(7 downto 0);
  begin
    file_open(st, f, fname, read_mode);
    if st /= open_ok then
      report "cannot open " & fname severity failure;
    end if;
    for i in 0 to n-1 loop
      readline(f, l);
      hread(l, v);
      got := MEM.read(base + i);
      if got /= v then
        if bad < 5 then
          report tag & " mismatch at +" & integer'image(i) & ": got " &
                 to_hstring(got) & " expected " & to_hstring(v) severity warning;
        end if;
        bad := bad + 1;
      end if;
    end loop;
    file_close(f);
    return bad;
  end function;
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

  u_dut : entity work.nn_top
    port map (clk => clk, rst => rst, enable => '1', have_frame => '1',
              lock => lock, lock_buf => 0,
              boxes => boxes, num_boxes => nbox, boxes_upd => upd, busy => open,
              last_cycles => cycles,
              m_req => p_req(PORT_NN), m_we => p_we(PORT_NN), m_addr => p_addr(PORT_NN),
              m_wdata => p_wdata(PORT_NN), m_ack => p_ack(PORT_NN), m_rdata => rdata,
              dbg_layer_done => ldone, dbg_layer => lidx);

  -- preload the camera frame into buffer 0, then release reset
  process
    file f : text;
    variable l : line;
    variable v : std_logic_vector(7 downto 0);
  begin
    file_open(f, VEC & "/frame.hex", read_mode);
    for i in 0 to FRAME_BYTES-1 loop
      readline(f, l);
      hread(l, v);
      MEM.write(FRAME_BASE(0) + i, v);
    end loop;
    file_close(f);
    wait for 100 ns;
    wait until rising_edge(clk);
    rst <= '0';
    wait;
  end process;

  -- per-layer checks
  process
    variable cfg : layer_cfg_t;
    variable n, bad : natural;
    variable idx : string(1 to 2);
    variable t0 : time;
    variable errs : natural := 0;
  begin
    wait until rst = '0';
    t0 := now;
    loop
      wait until rising_edge(clk) and (ldone = '1' or upd = '1');
      if upd = '1' then
        exit;
      end if;
      if lidx = 0 then
        bad := check(VEC & "/input.hex", NN_IN_BASE, 96*128*4, "input");
        report "input tensor: " & integer'image(bad) & " mismatches";
        errs := errs + bad;
      end if;
      cfg := LAYERS(lidx);
      n := cfg.h_out * 2**cfg.lw_out * 2**cfg.lc_out;
      if lidx < 10 then idx := "0" & integer'image(lidx);
      else idx := integer'image(lidx); end if;
      bad := check(VEC & "/layer_" & idx & ".hex", cfg.out_base, n, "layer " & idx);
      if cfg.full_en then
        bad := bad + check(VEC & "/layer_" & idx & "_full.hex", cfg.in2_base,
                           cfg.h_in * 2**cfg.lw_in * 2**cfg.lc_in, "layer " & idx & " full");
      end if;
      report "layer " & idx & " op=" & integer'image(cfg.op) & " bytes=" & integer'image(n) &
             " mismatches=" & integer'image(bad) & "  t=" & time'image(now - t0);
      errs := errs + bad;
      err_layers <= errs;
      layers_seen <= lidx + 1;
    end loop;
    wait;
  end process;

  -- final boxes
  process
    file f : text;
    variable l : line;
    variable slot, valid, x1, y1, x2, y2, sc : integer;
    variable c : character;
    variable bad : natural := 0;
  begin
    wait until rising_edge(clk) and upd = '1';
    file_open(f, VEC & "/boxes.txt", read_mode);
    readline(f, l);                                    -- header
    for i in 0 to MAX_BOXES-1 loop
      readline(f, l);
      read(l, slot); read(l, valid); read(l, x1); read(l, y1); read(l, x2); read(l, y2); read(l, sc);
      if valid = 1 then
        if boxes(i).valid /= '1' or to_integer(boxes(i).x1) /= x1*5 or
           to_integer(boxes(i).y1) /= y1*5 or to_integer(boxes(i).x2) /= x2*5+4 or
           to_integer(boxes(i).y2) /= y2*5+4 then
          report "box " & integer'image(i) & " mismatch" severity warning;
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
    report "inference took " & integer'image(to_integer(cycles)) & " cycles ("
           & integer'image(to_integer(cycles) / 75000) & " ms at 75 MHz)";
    report "layers checked: " & integer'image(layers_seen) & " / " & integer'image(NUM_LAYERS);
    if err_layers + bad = 0 and layers_seen = NUM_LAYERS then
      report "TB_NN PASS" severity note;
    else
      report "TB_NN FAIL: " & integer'image(err_layers + bad) & " mismatches" severity error;
    end if;
    finished <= true;
    std.env.finish;
  end process;
end architecture;
