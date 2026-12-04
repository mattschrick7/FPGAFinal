-- Dual-clock FIFO with Gray-coded pointers (camera PCLK -> system clock).
-- Read side is first-word-fall-through: rd_data is valid whenever empty='0';
-- pulse rd_en to pop it.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity async_fifo is
  generic (
    WIDTH : positive := 9;
    ABITS : positive := 10          -- depth = 2**ABITS
  );
  port (
    -- write side
    wr_clk  : in  std_logic;
    wr_rst  : in  std_logic;        -- synchronous to wr_clk, active high
    wr_en   : in  std_logic;
    wr_data : in  std_logic_vector(WIDTH-1 downto 0);
    full    : out std_logic;
    overflow: out std_logic;        -- sticky: a write was dropped
    -- read side
    rd_clk  : in  std_logic;
    rd_rst  : in  std_logic;        -- synchronous to rd_clk, active high
    rd_en   : in  std_logic;
    rd_data : out std_logic_vector(WIDTH-1 downto 0);
    empty   : out std_logic
  );
end entity;

architecture rtl of async_fifo is
  type ram_t is array (0 to 2**ABITS-1) of std_logic_vector(WIDTH-1 downto 0);
  signal ram : ram_t;

  function bin2gray(b : unsigned) return unsigned is
  begin
    return b xor shift_right(b, 1);
  end function;
  function gray2bin(g : unsigned) return unsigned is
    variable b : unsigned(g'range);
  begin
    b(b'high) := g(g'high);
    for i in g'high-1 downto g'low loop
      b(i) := b(i+1) xor g(i);
    end loop;
    return b;
  end function;

  -- pointers have one extra bit to tell full from empty
  signal wbin, wgray : unsigned(ABITS downto 0) := (others => '0');
  signal rbin, rgray : unsigned(ABITS downto 0) := (others => '0');
  signal wgray_s1, wgray_s2 : unsigned(ABITS downto 0) := (others => '0');  -- in rd domain
  signal rgray_s1, rgray_s2 : unsigned(ABITS downto 0) := (others => '0');  -- in wr domain
  attribute ASYNC_REG : string;
  attribute ASYNC_REG of wgray_s1, wgray_s2, rgray_s1, rgray_s2 : signal is "TRUE";

  signal full_i, empty_i : std_logic;
  signal ovf : std_logic := '0';
  signal rd_q : std_logic_vector(WIDTH-1 downto 0) := (others => '0');
  signal rd_addr : unsigned(ABITS-1 downto 0);
begin
  ---------------------------------------------------------------------------
  -- write domain
  ---------------------------------------------------------------------------
  full_i <= '1' when wgray = (not rgray_s2(ABITS downto ABITS-1)) & rgray_s2(ABITS-2 downto 0) else '0';
  full <= full_i;
  overflow <= ovf;

  process(wr_clk)
    variable nb : unsigned(ABITS downto 0);
  begin
    if rising_edge(wr_clk) then
      rgray_s1 <= rgray;
      rgray_s2 <= rgray_s1;
      if wr_rst = '1' then
        wbin <= (others => '0');
        wgray <= (others => '0');
        ovf <= '0';
      elsif wr_en = '1' then
        if full_i = '0' then
          ram(to_integer(wbin(ABITS-1 downto 0))) <= wr_data;
          nb := wbin + 1;
          wbin <= nb;
          wgray <= bin2gray(nb);
        else
          ovf <= '1';
        end if;
      end if;
    end if;
  end process;

  ---------------------------------------------------------------------------
  -- read domain (FWFT: the RAM is read at the *next* address as soon as we pop)
  ---------------------------------------------------------------------------
  empty_i <= '1' when rgray = wgray_s2 else '0';
  empty <= empty_i;

  rd_addr <= (rbin(ABITS-1 downto 0) + 1) when (rd_en = '1' and empty_i = '0')
             else rbin(ABITS-1 downto 0);

  process(rd_clk)
    variable nb : unsigned(ABITS downto 0);
  begin
    if rising_edge(rd_clk) then
      wgray_s1 <= wgray;
      wgray_s2 <= wgray_s1;
      rd_q <= ram(to_integer(rd_addr));
      if rd_rst = '1' then
        rbin <= (others => '0');
        rgray <= (others => '0');
      elsif rd_en = '1' and empty_i = '0' then
        nb := rbin + 1;
        rbin <= nb;
        rgray <= bin2gray(nb);
      end if;
    end if;
  end process;
  rd_data <= rd_q;
end architecture;
