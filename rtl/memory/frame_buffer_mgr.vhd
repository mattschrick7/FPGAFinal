-- Triple-buffer bookkeeping for the three RGB565 frames in SRAM.
--
-- Roles: cam_buf (camera writing), disp_buf (newest complete frame),
-- plus buffers pinned by the VGA (the one it is scanning out this frame),
-- the NN input loader and the UART frame dump.
--
-- When the camera finishes a frame it becomes the new disp_buf and the
-- camera moves to a buffer nobody is using. If every other buffer is busy,
-- the frame is dropped (camera rewrites the same buffer). In picture mode
-- disp_buf is frozen, so the display and NN keep using the same still frame.
library ieee;
use ieee.std_logic_1164.all;
use work.fpga_pkg.all;

entity frame_buffer_mgr is
  port (
    clk        : in  std_logic;
    rst        : in  std_logic;
    picture    : in  std_logic;                  -- '1' = freeze display (picture mode)
    cam_done   : in  std_logic;                  -- pulse: camera finished cam_buf
    cam_buf    : out natural range 0 to 2;
    disp_buf   : out natural range 0 to 2;
    have_frame : out std_logic;                  -- at least one complete frame exists
    vga_buf    : in  natural range 0 to 2;       -- buffer the VGA is currently reading
    -- locks pin the current disp_buf until released
    nn_lock    : in  std_logic;                  -- level: hold while loading
    nn_buf     : out natural range 0 to 2;
    dbg_lock   : in  std_logic;
    dbg_buf    : out natural range 0 to 2;
    dropped    : out std_logic                   -- pulse: a frame was dropped
  );
end entity;

architecture rtl of frame_buffer_mgr is
  signal cam_r  : natural range 0 to 2 := 0;
  signal disp_r : natural range 0 to 2 := 1;
  signal nn_r, dbg_r : natural range 0 to 2 := 1;
  signal nn_l, dbg_l : std_logic := '0';
  signal have_r : std_logic := '0';
  signal drop_r : std_logic := '0';
begin
  cam_buf <= cam_r;
  disp_buf <= disp_r;
  nn_buf <= nn_r;
  dbg_buf <= dbg_r;
  have_frame <= have_r;
  dropped <= drop_r;

  process(clk)
    variable busy : std_logic_vector(0 to 2);
    variable free_i : integer range -1 to 2;
  begin
    if rising_edge(clk) then
      drop_r <= '0';
      if rst = '1' then
        cam_r <= 0;
        disp_r <= 1;
        nn_l <= '0';
        dbg_l <= '0';
        have_r <= '0';
      else
        -- locks latch the display buffer at the moment they are taken
        if nn_lock = '1' and nn_l = '0' then
          nn_r <= disp_r;
        end if;
        nn_l <= nn_lock;
        if dbg_lock = '1' and dbg_l = '0' then
          dbg_r <= disp_r;
        end if;
        dbg_l <= dbg_lock;

        if cam_done = '1' then
          if picture = '1' and have_r = '1' then
            null;                                 -- frozen: camera reuses its buffer
          else
            busy := (others => '0');
            busy(cam_r) := '1';                   -- becomes the new display buffer
            busy(vga_buf) := '1';
            if nn_l = '1' then busy(nn_r) := '1'; end if;
            if dbg_l = '1' then busy(dbg_r) := '1'; end if;
            free_i := -1;
            for i in 2 downto 0 loop
              if busy(i) = '0' then
                free_i := i;
              end if;
            end loop;
            if free_i >= 0 then
              disp_r <= cam_r;
              cam_r <= free_i;
              have_r <= '1';
            else
              drop_r <= '1';
            end if;
          end if;
        end if;
      end if;
    end if;
  end process;
end architecture;
