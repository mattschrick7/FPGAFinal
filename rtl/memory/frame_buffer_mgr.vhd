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
  ---------------------------------------------------------------------------
  -- Current roles and reader locks
  ---------------------------------------------------------------------------
  -- Several readers may share one completed frame. The camera must always
  -- have a different buffer from every protected reader.
  signal cam_r  : natural range 0 to 2 := 0;
  signal disp_r : natural range 0 to 2 := 1;
  signal nn_r, dbg_r : natural range 0 to 2 := 1;
  -- Delayed lock levels detect a new acquisition and retain old protection
  -- through the edge where a reader releases its lock.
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
    -- A temporary protection mask, rebuilt for each attempted rotation.
    -- free_i = -1 means there is no safe destination for the next camera frame.
    variable busy : std_logic_vector(0 to 2);
    variable free_i : integer range -1 to 2;
  begin
    if rising_edge(clk) then
      -- Report each dropped publication as a single clock pulse.
      drop_r <= '0';
      if rst = '1' then
        -- These are initial role assignments, not valid stored images.
        -- have_r stays low until the first complete frame is published.
        cam_r <= 0;
        disp_r <= 1;
        nn_r <= 1;
        dbg_r <= 1;
        nn_l <= '0';
        dbg_l <= '0';
        have_r <= '0';
      else
        ---------------------------------------------------------------------
        -- Reader acquisition
        ---------------------------------------------------------------------
        -- On a low-to-high lock transition, snapshot the published frame.
        -- Hold that index even if newer camera frames arrive. The reader
        -- must allow this registered selection to update before reading it.
        if nn_lock = '1' and nn_l = '0' then
          nn_r <= disp_r;
        end if;
        nn_l <= nn_lock;
        if dbg_lock = '1' and dbg_l = '0' then
          dbg_r <= disp_r;
        end if;
        dbg_l <= dbg_lock;

        ---------------------------------------------------------------------
        -- Publish a completed image and choose the next writable buffer
        ---------------------------------------------------------------------
        if cam_done = '1' then
          if picture = '1' and have_r = '1' then
            -- Keep the existing still image. The camera can keep capturing
            -- into its own buffer without changing what readers see.
            -- Before the FIRST image, allow publication even in picture mode.
            null;                                 -- frozen: camera reuses its buffer
          else
            -- Protect the incoming completed frame, the published frame,
            -- the VGA snapshot, and any older frames still locked by readers.
            busy := (others => '0');
            busy(cam_r) := '1';                   -- becomes the new display buffer
            busy(disp_r) := '1';                  -- a same-edge reader can take this frame
            busy(vga_buf) := '1';
            -- Signal assignments above take effect after this process.
            -- A newly asserted lock therefore still has nn_l/dbg_l = '0';
            -- reserving disp_r above protects its same-edge acquisition.
            if nn_l = '1' then busy(nn_r) := '1'; end if;
            if dbg_l = '1' then busy(dbg_r) := '1'; end if;
            -- Walking downward and overwriting free_i selects the lowest
            -- available index. Which free index wins is not otherwise special.
            free_i := -1;
            for i in 2 downto 0 loop
              if busy(i) = '0' then
                free_i := i;
              end if;
            end loop;
            if free_i >= 0 then
              -- Rotate roles atomically; no SRAM copying is necessary.
              -- VGA adopts disp_r at its next vertical-blank snapshot.
              disp_r <= cam_r;
              cam_r <= free_i;
              have_r <= '1';
            else
              -- Do not publish this frame: there would be nowhere safe for
              -- the next capture. Reuse cam_r and leave all readers intact.
              drop_r <= '1';
            end if;
          end if;
        end if;
      end if;
    end if;
  end process;
end architecture;