-- Whole-system test of top.vhd: OV7670 model + SRAM model + UART.
-- Waits for the first finished inference (led1 toggles), then asks for the
-- boxes over the UART ('B') and the status ('S'), the same way
-- python/uart_viewer.py does, and checks the box against boxes.txt.
-- Simulates ~260 ms of hardware time (several minutes with ghdl-llvm).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb_top is
  generic (VEC : string := "../vectors/face_left06"; TYSON : boolean := false);
end entity;

architecture sim of tb_top is
  constant BIT_T : time := 1 sec / 921_600;
  signal clk12 : std_logic := '0';
  signal btn : std_logic_vector(1 downto 0) := "01";      -- hold reset at start
  signal led : std_logic_vector(1 downto 0);
  signal lr, lg, lb, utx, urx : std_logic;
  signal ma : std_logic_vector(18 downto 0);
  signal mdb : std_logic_vector(7 downto 0);
  signal oen, wen, cen : std_logic;
  signal vr, vg, vb : std_logic_vector(3 downto 0);
  signal hs, vs : std_logic;
  signal pclk, cvs, chref, xclk, sioc, siod, crst, cpwdn : std_logic;
  signal cd : std_logic_vector(7 downto 0);
  signal frames : natural;
  signal cam_en : std_logic := '0';
begin
  clk12 <= not clk12 after 41.6667 ns;
  siod <= 'H';                                           -- external pull-up

  u_dut : entity work.top
    generic map (USE_TYSON_NN => TYSON, CAM_DELAY_MS => 0, CAM_SCCB_HZ => 2_000_000)
    port map (sysclk => clk12, btn => btn, led => led, led0_r => lr, led0_g => lg, led0_b => lb,
              uart_rxd_out => utx, uart_txd_in => urx,
              MemAdr => ma, MemDB => mdb, RamOEn => oen, RamWEn => wen, RamCEn => cen,
              vga_r => vr, vga_g => vg, vga_b => vb, vga_hs => hs, vga_vs => vs,
              cam_pclk => pclk, cam_xclk => xclk, cam_vsync => cvs, cam_href => chref, cam_d => cd,
              cam_sioc => sioc, cam_siod => siod, cam_reset => crst, cam_pwdn => cpwdn);

  u_sram : entity work.sram_model port map (addr => ma, dq => mdb, ce_n => cen, oe_n => oen, we_n => wen);

  cam_en <= led(0);                                      -- stream once SCCB init is done
  u_cam : entity work.ov7670_model
    generic map (FRAME_FILE => VEC & "/frame.hex", PCLK_PERIOD => 160 ns)
    port map (enable => cam_en, pclk => pclk, vsync => cvs, href => chref, d => cd, frames => frames);

  process
    procedure send(b : std_logic_vector(7 downto 0)) is
    begin
      urx <= '0'; wait for BIT_T;
      for i in 0 to 7 loop urx <= b(i); wait for BIT_T; end loop;
      urx <= '1'; wait for BIT_T / 4;     -- the reply starts mid stop bit
    end procedure;
    procedure recv(b : out std_logic_vector(7 downto 0)) is
    begin
      wait until utx = '0';
      wait for BIT_T * 1.5;
      for i in 0 to 7 loop b(i) := utx; wait for BIT_T; end loop;
    end procedure;
    type bytes_t is array (0 to 80) of std_logic_vector(7 downto 0);
    variable rx : bytes_t;
    variable n : natural;
    variable bad : natural := 0;
    file f : text;
    variable l : line;
    variable slot, valid, x1, y1, x2, y2, sc : integer;
    variable got : integer;
  begin
    urx <= '1';
    wait for 2 us;
    btn(0) <= '0';
    wait until led(0) = '1';
    report "camera configured at " & time'image(now);
    wait until led(1)'event;                             -- first inference finished
    report "first inference finished at " & time'image(now) & " (camera frames: " & integer'image(frames) & ")";

    -- 'B': "BOX" + count + 8 x 9 bytes
    send(x"42");
    for i in 0 to 3 + 1 + 72 - 1 loop recv(rx(i)); end loop;
    if rx(0) /= x"42" or rx(1) /= x"4F" or rx(2) /= x"58" then
      report "bad BOX header" severity error; bad := bad + 1;
    end if;
    n := to_integer(unsigned(rx(3)));
    report "UART reports " & integer'image(n) & " box(es)";
    file_open(f, VEC & "/boxes.txt", read_mode);
    readline(f, l);
    for i in 0 to 7 loop
      readline(f, l);
      read(l, slot); read(l, valid); read(l, x1); read(l, y1); read(l, x2); read(l, y2); read(l, sc);
      if to_integer(unsigned(rx(4 + i*9))) /= valid then
        report "slot " & integer'image(i) & " valid mismatch" severity error; bad := bad + 1;
      elsif valid = 1 then
        got := to_integer(unsigned(rx(5 + i*9)) & unsigned(rx(6 + i*9)));
        if got /= x1 * 5 then bad := bad + 1; end if;
        got := to_integer(unsigned(rx(7 + i*9)) & unsigned(rx(8 + i*9)));
        if got /= y1 * 5 then bad := bad + 1; end if;
        got := to_integer(unsigned(rx(9 + i*9)) & unsigned(rx(10 + i*9)));
        if got /= x2 * 5 + 4 then bad := bad + 1; end if;
        got := to_integer(unsigned(rx(11 + i*9)) & unsigned(rx(12 + i*9)));
        if got /= y2 * 5 + 4 then bad := bad + 1; end if;
        report "slot " & integer'image(i) & " expected (" & integer'image(x1*5) & "," & integer'image(y1*5) &
               ")-(" & integer'image(x2*5+4) & "," & integer'image(y2*5+4) & "), errors " & integer'image(bad);
      end if;
    end loop;
    file_close(f);

    -- 'S': "STA" + cycles(4) + status
    send(x"53");
    for i in 0 to 7 loop recv(rx(i)); end loop;
    report "STA: inference cycles = " &
           integer'image(to_integer(unsigned(rx(3)) & unsigned(rx(4)) & unsigned(rx(5)) & unsigned(rx(6)))) &
           ", status = " & to_hstring(rx(7));
    if rx(7)(7) /= '1' or rx(7)(6) /= '0' then
      report "status: camera not ok or FIFO overflow" severity error; bad := bad + 1;
    end if;

    if bad = 0 then report "TB_TOP PASS"; else report "TB_TOP FAIL: " & integer'image(bad) severity error; end if;
    std.env.finish;
  end process;
end architecture;
