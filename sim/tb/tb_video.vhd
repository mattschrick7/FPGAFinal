-- Video path integration test:
--   OV7670 model -> camera_top (SCCB init + DVP + CDC FIFO) -> cam_writer ->
--   frame_buffer_mgr -> SRAM -> vga_display (+ box overlay).
-- Checks: the first SCCB register writes, the frame stored in SRAM, and
-- every pixel of a VGA frame (4x upscale + box edges), plus picture mode.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.fpga_pkg.all;
use work.sram_mem_inst.all;

entity tb_video is
  generic (VEC : string := "../vectors/face_left06");
end entity;

architecture sim of tb_video is
  signal clk : std_logic := '0';
  signal rst : std_logic := '1';
  signal finished : boolean := false;

  -- camera
  signal pclk, cvs, chref : std_logic;
  signal cd : std_logic_vector(7 downto 0);
  signal sioc, siod_low, cam_ok, cam_ovf, s_valid, s_sof, s_ready, cam_done : std_logic;
  signal s_data : byte_t;
  signal cam_frames : natural;

  -- buffers / SRAM
  signal cam_buf, disp_buf, vga_buf, nn_buf, dbg_buf : natural range 0 to 2;
  signal have_frame : std_logic;
  signal picture : std_logic := '0';
  signal p_req, p_we, p_ack : std_logic_vector(NUM_SRAM_PORTS-1 downto 0) := (others => '0');
  signal p_addr : sram_addr_array_t(0 to NUM_SRAM_PORTS-1) := (others => (others => '0'));
  signal p_wdata : byte_array_t(0 to NUM_SRAM_PORTS-1) := (others => (others => '0'));
  signal rdata, dq_o, dq_i : byte_t;
  signal dq_oe, ce_n, oe_n, we_n : std_logic;
  signal sa : sram_addr_t;
  signal dq : std_logic_vector(7 downto 0);

  -- VGA
  signal boxes : box_array_t := (others => BOX_NONE);
  signal vr, vg, vb : std_logic_vector(3 downto 0);
  signal vhs, vvs : std_logic;

  -- SCCB monitor
  type wr_t is array (0 to 2) of std_logic_vector(23 downto 0);
  signal sccb_log : wr_t := (others => (others => '0'));
  signal sccb_n : natural := 0;

  type frame_t is array (0 to FRAME_BYTES-1) of std_logic_vector(7 downto 0);
  impure function load return frame_t is
    file f : text open read_mode is VEC & "/frame.hex";
    variable l : line;
    variable v : std_logic_vector(7 downto 0);
    variable m : frame_t;
  begin
    for i in m'range loop
      readline(f, l); hread(l, v); m(i) := v;
    end loop;
    return m;
  end function;
  constant FRAME : frame_t := load;
begin
  clk <= not clk after 6.666666667 ns when not finished;   -- 75 MHz

  u_cam_model : entity work.ov7670_model
    generic map (FRAME_FILE => VEC & "/frame.hex", PCLK_PERIOD => 160 ns)
    port map (enable => cam_ok, pclk => pclk, vsync => cvs, href => chref, d => cd, frames => cam_frames);

  u_cam : entity work.camera_top
    generic map (SCCB_HZ => 5_000_000, DELAY_MS => 0)
    port map (clk => clk, rst => rst, init_done => cam_ok, overflow => cam_ovf,
              s_valid => s_valid, s_sof => s_sof, s_data => s_data, s_ready => s_ready,
              cam_pclk => pclk, cam_vsync => cvs, cam_href => chref, cam_d => cd,
              cam_sioc => sioc, cam_siod_low => siod_low, cam_reset_n => open, cam_pwdn => open);

  u_camw : entity work.cam_writer
    port map (clk => clk, rst => rst, enable => cam_ok, s_valid => s_valid, s_sof => s_sof,
              s_data => s_data, s_ready => s_ready, buf => cam_buf, frame_done => cam_done,
              m_req => p_req(PORT_CAM), m_addr => p_addr(PORT_CAM),
              m_wdata => p_wdata(PORT_CAM), m_ack => p_ack(PORT_CAM));
  p_we(PORT_CAM) <= '1';

  u_fbm : entity work.frame_buffer_mgr
    port map (clk => clk, rst => rst, picture => picture, cam_done => cam_done,
              cam_buf => cam_buf, disp_buf => disp_buf, have_frame => have_frame,
              vga_buf => vga_buf, nn_lock => '0', nn_buf => nn_buf,
              dbg_lock => '0', dbg_buf => dbg_buf, dropped => open);

  u_sram_model : entity work.sram_model
    port map (addr => sa, dq => dq, ce_n => ce_n, oe_n => oe_n, we_n => we_n);
  dq <= dq_o after 1 ns when dq_oe = '1' else (others => 'Z');
  dq_i <= dq;
  u_ctrl : entity work.sram_ctrl
    port map (clk => clk, rst => rst, p_req => p_req, p_we => p_we, p_addr => p_addr,
              p_wdata => p_wdata, p_ack => p_ack, rdata => rdata,
              sram_addr => sa, sram_dq_o => dq_o, sram_dq_i => dq_i, sram_dq_oe => dq_oe,
              sram_ce_n => ce_n, sram_oe_n => oe_n, sram_we_n => we_n);

  u_vga : entity work.vga_display
    port map (clk => clk, rst => rst, disp_buf => disp_buf, have_frame => have_frame,
              vga_buf => vga_buf, boxes => boxes,
              m_req => p_req(PORT_VGA), m_addr => p_addr(PORT_VGA),
              m_ack => p_ack(PORT_VGA), m_rdata => rdata,
              vga_r => vr, vga_g => vg, vga_b => vb, vga_hs => vhs, vga_vs => vvs);

  boxes(0) <= (valid => '1', x1 => to_unsigned(100, 10), y1 => to_unsigned(80, 10),
               x2 => to_unsigned(300, 10), y2 => to_unsigned(250, 10));

  -- SCCB monitor: SIOD is open-drain (released = '1')
  process
    variable sh : std_logic_vector(26 downto 0);
    variable siod : std_logic;
  begin
    loop
      -- start condition: SIOD falls while SIOC high
      wait until siod_low'event and siod_low = '1' and sioc = '1';
      for i in 26 downto 0 loop
        wait until rising_edge(sioc);
        siod := not siod_low;
        sh(i) := siod;
      end loop;
      if sccb_n < 3 then
        sccb_log(sccb_n) <= sh(26 downto 19) & sh(17 downto 10) & sh(8 downto 1);
      end if;
      sccb_n <= sccb_n + 1;
    end loop;
  end process;

  process
    variable bad, nchk : natural := 0;
    variable t0 : time;
    variable hi, lo : std_logic_vector(7 downto 0);
    variable w : std_logic_vector(15 downto 0);
    variable er, eg, eb : std_logic_vector(3 downto 0);
    variable inside, edge : boolean;
    variable frozen : natural range 0 to 2;
    variable hs_lo, hs_t0 : time;
  begin
    wait for 100 ns;
    wait until rising_edge(clk);
    rst <= '0';

    -- 1. SCCB
    wait until cam_ok = '1';
    report "camera init done at " & time'image(now) & ", " & integer'image(sccb_n) & " SCCB writes";
    assert sccb_log(0) = x"421280" report "SCCB write 0 wrong: " & to_hstring(sccb_log(0)) severity error;
    assert sccb_log(1) = x"421204" report "SCCB write 1 wrong: " & to_hstring(sccb_log(1)) severity error;
    assert sccb_log(2) = x"421100" report "SCCB write 2 wrong: " & to_hstring(sccb_log(2)) severity error;
    if sccb_log(0) /= x"421280" or sccb_log(1) /= x"421204" or sccb_log(2) /= x"421100" then
      bad := bad + 1;
    end if;

    -- 2. frame in SRAM
    wait until cam_frames >= 2 and have_frame = '1';
    wait for 1 us;
    for i in 0 to FRAME_BYTES-1 loop
      if MEM.read(FRAME_BASE(disp_buf) + i) /= FRAME(i) then
        bad := bad + 1;
      end if;
    end loop;
    report "frame buffer " & integer'image(disp_buf) & " checked, errors so far " & integer'image(bad);
    assert cam_ovf = '0' report "camera FIFO overflow" severity error;

    -- 3. one full VGA frame, pixel by pixel
    wait until falling_edge(vvs);                     -- line 490; frame latch happens at 500
    t0 := now;
    for y in 0 to 479 loop
      for x in 0 to 639 loop
        wait for t0 + ((35 + y) * 800 + x) * 40 ns + 20 ns - now;
        hi := FRAME((y / 4) * 320 + (x / 4) * 2);
        lo := FRAME((y / 4) * 320 + (x / 4) * 2 + 1);
        w := hi & lo;
        er := w(15 downto 12); eg := w(10 downto 7); eb := w(4 downto 1);
        inside := x >= 100 and x <= 300 and y >= 80 and y <= 250;
        edge := x <= 101 or x >= 299 or y <= 81 or y >= 249;
        if inside and edge then
          er := x"0"; eg := x"F"; eb := x"0";
        end if;
        nchk := nchk + 1;
        if vr /= er or vg /= eg or vb /= eb then
          if bad < 10 then
            report "pixel (" & integer'image(x) & "," & integer'image(y) & ") got " &
                   to_hstring(vr & vg & vb) & " expected " & to_hstring(er & eg & eb) severity warning;
          end if;
          bad := bad + 1;
        end if;
      end loop;
    end loop;
    report integer'image(nchk) & " VGA pixels checked, errors so far " & integer'image(bad);

    -- 4. sync widths
    wait until falling_edge(vhs);
    hs_t0 := now;
    wait until rising_edge(vhs);
    hs_lo := now - hs_t0;
    wait until falling_edge(vhs);
    report "hsync low " & time'image(hs_lo) & ", line period " & time'image(now - hs_t0);
    -- 75 MHz / 3 is not an exact number of fs, so allow 1 ns of rounding
    if abs(hs_lo - 96 * 40 ns) > 1 ns or abs((now - hs_t0) - 800 * 40 ns) > 1 ns then bad := bad + 1; end if;

    -- 5. picture mode freezes the display buffer
    picture <= '1';
    wait until rising_edge(clk);
    frozen := disp_buf;
    wait until cam_frames >= 5;
    if disp_buf /= frozen then
      report "picture mode did not freeze the display buffer" severity error;
      bad := bad + 1;
    end if;
    picture <= '0';
    wait until cam_frames >= 7;
    if disp_buf = frozen then
      report "display buffer did not resume after picture mode" severity error;
      bad := bad + 1;
    end if;

    if bad = 0 then
      report "TB_VIDEO PASS";
    else
      report "TB_VIDEO FAIL: " & integer'image(bad) & " errors" severity error;
    end if;
    finished <= true;
    std.env.finish;
  end process;
end architecture;
