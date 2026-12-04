-- System-wide constants and types shared by every subsystem.
-- If you change a number here, check python/yunet_model.py too.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package fpga_pkg is
  ---------------------------------------------------------------------------
  -- Clocking
  ---------------------------------------------------------------------------
  -- 75 MHz (MMCM in clk_gen.vhd). Every CLK_HZ generic defaults to this value.
  -- The VGA pixel enable in vga_display.vhd is clk/3 = 25 MHz.
  constant SYS_CLK_HZ : natural := 75_000_000;

  ---------------------------------------------------------------------------
  -- Camera frame (OV7670 QQVGA, RGB565, 2 bytes/pixel, byte0 = RRRRRGGG)
  ---------------------------------------------------------------------------
  constant FRAME_W     : natural := 160;
  constant FRAME_H     : natural := 120;
  constant FRAME_BYTES : natural := FRAME_W * FRAME_H * 2;   -- 38400
  constant LINE_BYTES  : natural := FRAME_W * 2;             -- 320

  ---------------------------------------------------------------------------
  -- External SRAM (IS61WV5128BLL, 512K x 8) memory map
  --   0x00000 / 0x10000 / 0x20000 : three frame buffers
  --   0x30000 .. NN_MEM_TOP       : neural-network activations (see nn_config_pkg)
  ---------------------------------------------------------------------------
  constant SRAM_AW : natural := 19;
  subtype sram_addr_t is std_logic_vector(SRAM_AW-1 downto 0);
  subtype byte_t is std_logic_vector(7 downto 0);

  type frame_base_array_t is array (0 to 2) of natural;
  constant FRAME_BASE : frame_base_array_t := (16#00000#, 16#10000#, 16#20000#);

  -- SRAM ports, lower index = higher priority
  constant NUM_SRAM_PORTS : natural := 4;
  constant PORT_VGA  : natural := 0;
  constant PORT_CAM  : natural := 1;
  constant PORT_DBG  : natural := 2;
  constant PORT_NN   : natural := 3;
  type sram_addr_array_t is array (natural range <>) of sram_addr_t;
  type byte_array_t is array (natural range <>) of byte_t;

  ---------------------------------------------------------------------------
  -- Bounding boxes (VGA 640x480 coordinates, inclusive corners)
  ---------------------------------------------------------------------------
  constant MAX_BOXES : natural := 8;
  type box_t is record
    valid : std_logic;
    x1, y1, x2, y2 : unsigned(9 downto 0);
  end record;
  type box_array_t is array (0 to MAX_BOXES-1) of box_t;
  constant BOX_NONE : box_t := (valid => '0', others => (others => '0'));

  function frame_addr(buf : natural range 0 to 2) return unsigned;
end package;

package body fpga_pkg is
  function frame_addr(buf : natural range 0 to 2) return unsigned is
  begin
    return to_unsigned(FRAME_BASE(buf), SRAM_AW);
  end function;
end package body;
