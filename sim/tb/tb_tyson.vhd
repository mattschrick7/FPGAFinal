-- End-to-end testbench for Tyson's NN (rtl/tyson): RGB565 frame in SRAM ->
-- tyson_top (SRAM loader, 41 layers, head decode) -> boxes.
-- Every write into the NN's feature-map RAM (the input copy and each layer's
-- output) is compared, in order, with python/export_tyson.py's writes.hex,
-- and the final boxes with boxes.txt.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.fpga_pkg.all;
use work.tnn_pkg.all;
use work.sram_mem_inst.all;

entity tb_tyson is
  generic (VEC : string := "../vectors_tyson/face_basketball1");
end entity;

architecture sim of tb_tyson is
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
  signal upd, lock : std_logic;
  signal cycles : unsigned(31 downto 0);
  signal finished : boolean := false;
  signal wr_errs, wr_count : natural := 0;
  signal wr_en : std_logic;
  signal wr_addr : unsigned(FMAP_ADDR_W-1 downto 0);
  signal wr_data : word_t;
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

  u_dut : entity work.tyson_top
    port map (clk => clk, rst => rst, enable => '1', have_frame => '1',
              lock => lock, lock_buf => 0,
              boxes => boxes, num_boxes => nbox, boxes_upd => upd, busy => open,
              last_cycles => cycles,
              m_req => p_req(PORT_NN), m_we => p_we(PORT_NN), m_addr => p_addr(PORT_NN),
              m_wdata => p_wdata(PORT_NN), m_ack => p_ack(PORT_NN), m_rdata => rdata,
              dbg_wr_en => wr_en, dbg_wr_addr => wr_addr, dbg_wr_data => wr_data);

  -- preload the camera frame into buffer 0, then release reset
  p_load : process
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

  -- every fmap RAM write vs writes.hex
  p_writes : process
    file f : text;
    variable l : line;
    variable ea : std_logic_vector(15 downto 0);
    variable ed : std_logic_vector(63 downto 0);
    variable n, bad : natural := 0;
    variable eof : boolean := false;
  begin
    file_open(f, VEC & "/writes.hex", read_mode);
    wait until rst = '0';
    loop
      wait until rising_edge(clk);
      exit when upd = '1';
      if wr_en = '1' then
        if endfile(f) then
          if bad < 5 then report "extra RAM write at " & to_hstring(wr_addr) severity warning; end if;
          bad := bad + 1;
        else
          readline(f, l);
          hread(l, ea);
          hread(l, ed);
          if unsigned(ea(FMAP_ADDR_W-1 downto 0)) /= wr_addr or ed /= wr_data then
            if bad < 10 then
              report "RAM write " & integer'image(n) & ": got " & to_hstring(wr_addr) & " " &
                     to_hstring(wr_data) & ", expected " & to_hstring(ea) & " " & to_hstring(ed)
                severity warning;
            end if;
            bad := bad + 1;
          end if;
        end if;
        n := n + 1;
        wr_count <= n;
        wr_errs <= bad;
      end if;
    end loop;
    if not endfile(f) then
      report "missing RAM writes after " & integer'image(n) severity warning;
      wr_errs <= bad + 1;
    end if;
    wait;
  end process;

  -- final boxes
  p_boxes : process
    file f : text;
    variable l : line;
    variable slot, valid, x1, y1, x2, y2, sc : integer;
    variable bad : natural := 0;
  begin
    wait until rising_edge(clk) and upd = '1';
    wait until rising_edge(clk);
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
           & integer'image(to_integer(cycles) / 75000) & " ms at 75 MHz), "
           & integer'image(nbox) & " box(es)";
    report "RAM writes checked: " & integer'image(wr_count) & ", mismatches: " & integer'image(wr_errs);
    if wr_errs + bad = 0 and wr_count > 0 then
      report "TB_TYSON PASS" severity note;
    else
      report "TB_TYSON FAIL" severity error;
    end if;
    finished <= true;
    std.env.finish;
  end process;
end architecture;
