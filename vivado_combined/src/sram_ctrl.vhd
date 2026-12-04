library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fpga_pkg.all;

entity sram_ctrl is
  generic (
    -- Defaults preserve the project's four-port memory interface (2 cycles per access, 26.7 ns at 75 MHz).
    N : positive := NUM_SRAM_PORTS;
    READ_CYCLES : positive := 2;
    WRITE_CYCLES : positive := 2
  );
  port (
    clk, rst : in std_logic;
    -- Each port submits one byte read/write. Only its own ack completes it;
    -- the shared rdata bus is meaningful to a reader on that ack cycle.
    p_req, p_we : in std_logic_vector(N-1 downto 0);
    p_addr : in sram_addr_array_t(0 to N-1);
    p_wdata : in byte_array_t(0 to N-1);
    p_ack : out std_logic_vector(N-1 downto 0);
    rdata : out byte_t;
    sram_addr : out sram_addr_t;
    sram_dq_o : out byte_t;
    sram_dq_i : in byte_t;
    sram_dq_oe : out std_logic;
    sram_ce_n, sram_oe_n, sram_we_n : out std_logic
  );
end entity;

architecture rtl of sram_ctrl is
  -- One transaction at a time: select a client, hold its pins, then ack it
  type state_t is (IDLE, READ_ACCESS, WRITE_SETUP, WRITE_ACCESS);
  signal state : state_t := IDLE;
  -- owner remembers who won arbitration even if other clients request later.
  signal owner : natural range 0 to N-1 := 0;
  signal ack_reg : std_logic_vector(N-1 downto 0) := (others => '0');
  signal addr_reg : sram_addr_t := (others => '0');
  signal write_data, read_data : byte_t := (others => '0');
  -- drive_data controls the FPGA side of the bidirectional data bus.
  -- ce_n/oe_n/we_n are active LOW: zero enables the named SRAM operation.
  signal drive_data : std_logic := '0';
  signal ce_n, oe_n, we_n : std_logic := '1';
  signal read_count : natural range 0 to READ_CYCLES-1 := 0;
  signal write_count : natural range 0 to WRITE_CYCLES-1 := 0;
  -- Ask Vivado to place these pin-facing registers near the I/O pins.
  attribute IOB : string;
  attribute IOB of addr_reg, write_data, ce_n, oe_n, we_n : signal is "TRUE";
begin
  p_ack <= ack_reg;
  rdata <= read_data;
  sram_addr <= addr_reg;
  sram_dq_o <= write_data;
  sram_dq_oe <= drive_data;
  sram_ce_n <= ce_n;
  sram_oe_n <= oe_n;
  sram_we_n <= we_n;

  process(clk)
    variable selected : integer range -1 to N-1;
  begin
    if rising_edge(clk) then
      -- Only the completion state below sets one owner's ack for this clock.
      ack_reg <= (others => '0');
      if rst = '1' then
        -- Deselect SRAM, end any strobe, and stop driving its data pins.
        state <= IDLE; owner <= 0;
        addr_reg <= (others => '0');
        write_data <= (others => '0'); read_data <= (others => '0');
        drive_data <= '0'; ce_n <= '1'; oe_n <= '1'; we_n <= '1';
        read_count <= 0; write_count <= 0;
      else
        case state is
          when IDLE =>
            -- Safe bus direction between accesses: neither side drives data.
            ce_n <= '1'; oe_n <= '1'; we_n <= '1'; drive_data <= '0';
            selected := -1;
            -- ack_reg here is the PREVIOUS clock's value. Do not accept
            -- the request the master is only just learning has completed.
            if unsigned(ack_reg) = 0 then
              -- First request wins: VGA 0, camera 1, debug 2, then NN 3
              -- This protects display deadlines but does not promise fairness
              for i in 0 to N-1 loop
                if p_req(i) = '1' then selected := i; exit; end if;
              end loop;
            end if;
            if selected >= 0 then
              -- Latch the winning request so its address/data cannot change
              -- in the middle of an external SRAM access.
              owner <= selected;
              addr_reg <= p_addr(selected);
              ce_n <= '0';
              if p_we(selected) = '1' then
                -- Put write address/data on the pins BEFORE lowering WE#.
                write_data <= p_wdata(selected); drive_data <= '1';
                state <= WRITE_SETUP;
              else
                -- For a read, release FPGA data drive and enable SRAM output.
                oe_n <= '0'; read_count <= 0; state <= READ_ACCESS;
              end if;
            end if;
          when READ_ACCESS =>
            -- Wait READ_CYCLES clocks from launching the address. On the
            -- final edge, capture data and assert ack together for the client.
            if read_count = READ_CYCLES-1 then
              read_data <= sram_dq_i;
              oe_n <= '1'; ack_reg(owner) <= '1'; state <= IDLE;
            else read_count <= read_count + 1; end if;
          when WRITE_SETUP =>
            -- Address/data have had one setup clock. Start the write strobe.
            we_n <= '0'; write_count <= 0; state <= WRITE_ACCESS;
          when WRITE_ACCESS =>
            -- Count the clocks WE# is low; the default is 2 x 10 ns = 20 ns.
            if write_count = WRITE_CYCLES-1 then
              we_n <= '1'; ack_reg(owner) <= '1'; state <= IDLE;
            else write_count <= write_count + 1; end if;
        end case;
      end if;
    end if;
  end process;
end architecture;