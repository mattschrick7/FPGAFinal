library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- PCLK-domain RGB565 receiver. Assumes the sensor is configured to output
-- 160 active RGB565 pixels per line, 120 active lines per frame, MSB first.
-- This module does not cross clock domains; use an async FIFO afterward.
entity camera_capture is
  generic (
    FRAME_WIDTH  : positive := 160;
    FRAME_HEIGHT : positive := 120
  );
  port (
    pclk        : in  std_logic;
    rst         : in  std_logic; -- synchronous, active high (PCLK domain)
    cam_vsync   : in  std_logic;
    cam_href    : in  std_logic;
    cam_data    : in  std_logic_vector(7 downto 0);
    pixel_data  : out std_logic_vector(15 downto 0);
    pixel_valid : out std_logic;
    pixel_x     : out unsigned(7 downto 0);
    pixel_y     : out unsigned(7 downto 0);
    frame_done  : out std_logic;
    frame_error : out std_logic
  );
end entity;

architecture rtl of camera_capture is
  signal high_byte       : std_logic_vector(7 downto 0) := (others => '0');
  signal have_high       : std_logic := '0';
  signal last_href       : std_logic := '0';
  signal last_vsync      : std_logic := '0';
  signal x_count         : integer range 0 to FRAME_WIDTH := 0;
  signal y_count         : integer range 0 to FRAME_HEIGHT := 0;
  signal pixel_data_r    : std_logic_vector(15 downto 0) := (others => '0');
  signal pixel_valid_r   : std_logic := '0';
  signal frame_done_r    : std_logic := '0';
  signal frame_error_r   : std_logic := '0';
  signal pixel_x_r       : unsigned(7 downto 0) := (others => '0');
  signal pixel_y_r       : unsigned(7 downto 0) := (others => '0');
begin
  assert FRAME_WIDTH <= 256 and FRAME_HEIGHT <= 256
    report "pixel_x/pixel_y outputs support at most 256 samples" severity failure;
  pixel_data <= pixel_data_r;
  pixel_valid <= pixel_valid_r;
  pixel_x <= pixel_x_r;
  pixel_y <= pixel_y_r;
  frame_done <= frame_done_r;
  frame_error <= frame_error_r;

  process (pclk)
  begin
    if rising_edge(pclk) then
      pixel_valid_r <= '0';
      frame_done_r <= '0';
      if rst = '1' then
        high_byte <= (others => '0');
        have_high <= '0';
        last_href <= '0';
        last_vsync <= '0';
        x_count <= 0;
        y_count <= 0;
        frame_error_r <= '0';
        pixel_data_r <= (others => '0');
        pixel_x_r <= (others => '0');
        pixel_y_r <= (others => '0');
      else
        last_href <= cam_href;
        last_vsync <= cam_vsync;
        if cam_vsync = '1' then
          -- Typical OV7670 VSYNC-high marks frame blanking.
          have_high <= '0';
          x_count <= 0;
          y_count <= 0;
          if last_vsync = '0' then
            frame_done_r <= '1';
            frame_error_r <= '0';
          end if;
        elsif cam_href = '0' then
          have_high <= '0';
          if last_href = '1' then
            if have_high = '1' or x_count /= FRAME_WIDTH then
              frame_error_r <= '1';
            end if;
            x_count <= 0;
            if y_count < FRAME_HEIGHT then
              y_count <= y_count + 1;
            end if;
          end if;
        elsif y_count < FRAME_HEIGHT then
          if last_href = '0' then
            -- New row starts here. First byte arrives on this PCLK.
            x_count <= 0;
            high_byte <= cam_data;
            have_high <= '1';
          elsif have_high = '0' then
            high_byte <= cam_data;
            have_high <= '1';
          else
            have_high <= '0';
            if x_count < FRAME_WIDTH then
              pixel_data_r <= high_byte & cam_data;
              pixel_x_r <= to_unsigned(x_count, pixel_x_r'length);
              pixel_y_r <= to_unsigned(y_count, pixel_y_r'length);
              pixel_valid_r <= '1';
              x_count <= x_count + 1;
            else
              frame_error_r <= '1';
            end if;
          end if;
        else
          frame_error_r <= '1';
        end if;
      end if;
    end if;
  end process;
end architecture;
