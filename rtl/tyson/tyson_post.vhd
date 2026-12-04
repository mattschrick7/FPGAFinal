-- Post-processing for Tyson's NN: head outputs -> face boxes.
-- Bit-exact with TysonPost in python/tyson_model.py.
--
-- tyson_nn streams the three head layers (8 lanes per cell: 0 cls, 1 obj,
-- 2..5 bbox dx, dy, dw, dh) while it runs. They are kept in a small buffer.
-- After the inference (start), every cell of the stride 8/16/32 grids is
-- checked:
--   score = SIG_CLS(stride)[cls] * SIG_OBJ(stride)[obj]   (0..65025)
--   if score >= SCORE_THRESH (sqrt score >= 0.6, as OpenCV's YuNet):
--     cx = ((col<<4) + BOX_OFF(stride)[dx]) << log2(stride)        (Q.4)
--     w/2 = (BOX_EXP(stride)[dw] << log2(stride)) >> 1
--     x1 = clamp((cx - w/2) >> 4), x2 = clamp((cx + w/2) >> 4), same for y
--     NMS insert into MAX_BOXES slots, the same rule as rtl/post/postproc.vhd
-- The LUTs come from gen/tyson_post_pkg.vhd (python/export_tyson.py), which
-- bakes in the head scales/zero points from tyson_nn/manifest.csv.
-- Output boxes are in VGA coordinates (x5).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fpga_pkg.all;
use work.tnn_pkg.all;
use work.tyson_post_pkg.all;

entity tyson_post is
  port (
    clk   : in  std_logic;
    rst   : in  std_logic;
    -- head stream from tyson_nn
    head_valid : in std_logic;
    head_data  : in word_t;
    head_scale : in unsigned(1 downto 0);
    head_cell  : in unsigned(7 downto 0);
    -- decode after the inference
    start : in  std_logic;
    busy  : out std_logic;
    done  : out std_logic;
    boxes : out box_array_t;           -- updated when done pulses
    num_boxes : out natural range 0 to MAX_BOXES
  );
end entity;

architecture rtl of tyson_post is
  constant NN_W : natural := 128;
  constant NN_H : natural := 96;
  type nat3_t is array (0 to 2) of natural;
  constant ROWS : nat3_t := (12, 6, 3);
  constant COLS : nat3_t := (16, 8, 4);
  constant SHFT : nat3_t := (3, 4, 5);
  constant HB_BASE : nat3_t := (0, 192, 240);   -- head buffer: stride 8, 16, 32

  type hbuf_t is array (0 to 255) of word_t;
  signal hbuf : hbuf_t;
  signal hb_raddr : natural range 0 to 255 := 0;
  signal hb_q : word_t := (others => '0');

  subtype c7_t is unsigned(6 downto 0);
  type slot_t is record
    valid : std_logic;
    x1, y1, x2, y2 : c7_t;
    score : unsigned(15 downto 0);
  end record;
  type slots_t is array (0 to MAX_BOXES-1) of slot_t;
  constant SLOT_NONE : slot_t := (valid => '0', score => (others => '0'), others => (others => '0'));

  type state_t is (S_IDLE, S_CELL, S_WAIT, S_READ, S_DEC1, S_THR, S_DEC2,
                   S_N1, S_N2, S_NB, S_NEXT, S_OUT);
  signal state : state_t := S_IDLE;
  signal si : natural range 0 to 2 := 0;
  signal r  : natural range 0 to 15 := 0;
  signal cc : natural range 0 to 15 := 0;
  signal idx : natural range 0 to 255 := 0;
  signal cell : lanes_t := (others => (others => '0'));
  signal score : unsigned(15 downto 0) := (others => '0');
  signal cx, cy, hw, hh : signed(23 downto 0) := (others => '0');
  signal cand : slot_t := SLOT_NONE;
  signal slots : slots_t := (others => SLOT_NONE);

  -- NMS scan state
  signal j : natural range 0 to MAX_BOXES-1 := 0;
  signal iw, ih : unsigned(7 downto 0) := (others => '0');
  signal area_b : unsigned(14 downto 0) := (others => '0');
  signal ov : std_logic_vector(MAX_BOXES-1 downto 0) := (others => '0');
  signal supp : std_logic := '0';
  signal first_free, first_ov, min_i : integer range -1 to MAX_BOXES-1 := -1;
  signal min_s : unsigned(15 downto 0) := (others => '0');
  signal pend : std_logic := '0';

  signal busy_r, done_r : std_logic := '0';
  signal boxes_r : box_array_t := (others => BOX_NONE);
  signal nb_r : natural range 0 to MAX_BOXES := 0;

  function clamp7(v : signed; hi : natural) return c7_t is
  begin
    if v < 0 then
      return (others => '0');
    elsif v > hi then
      return to_unsigned(hi, 7);
    else
      return resize(unsigned(v), 7);
    end if;
  end function;

  function area(s : slot_t) return unsigned is
  begin
    return resize((s.x2 - s.x1) * (s.y2 - s.y1), 15);
  end function;

  function u8(v : signed(7 downto 0)) return natural is
  begin
    return to_integer(unsigned(std_logic_vector(v)));
  end function;
begin
  busy <= busy_r;
  done <= done_r;
  boxes <= boxes_r;
  num_boxes <= nb_r;

  -- head buffer (one BRAM): written by the stream, read by the decoder
  process(clk)
    variable wa : natural range 0 to 255;
  begin
    if rising_edge(clk) then
      if head_valid = '1' then
        case head_scale is
          when "00"   => wa := HB_BASE(0) + to_integer(head_cell);
          when "01"   => wa := HB_BASE(1) + to_integer(head_cell(5 downto 0));
          when others => wa := HB_BASE(2) + to_integer(head_cell(3 downto 0));
        end case;
        hbuf(wa) <= head_data;
      end if;
      hb_q <= hbuf(hb_raddr);
    end if;
  end process;

  process(clk)
    variable lo, hi2 : unsigned(6 downto 0);
    variable inter : unsigned(15 downto 0);
    variable lhs, rhs : unsigned(19 downto 0);
    variable ovj : boolean;
    variable o0, o1 : signed(23 downto 0);
    variable e2, e3 : signed(23 downto 0);
    variable n : natural range 0 to MAX_BOXES;
  begin
    if rising_edge(clk) then
      done_r <= '0';
      if rst = '1' then
        state <= S_IDLE;
        busy_r <= '0';
      else
        case state is
          when S_IDLE =>
            if start = '1' then
              busy_r <= '1';
              slots <= (others => SLOT_NONE);
              pend <= '0';
              si <= 0; r <= 0; cc <= 0; idx <= 0;
              state <= S_CELL;
            end if;

          when S_CELL =>
            hb_raddr <= HB_BASE(si) + idx;
            state <= S_WAIT;

          when S_WAIT =>                           -- BRAM read latency
            state <= S_READ;

          when S_READ =>
            cell <= unpack(hb_q);
            state <= S_DEC1;

          when S_DEC1 =>
            score <= SIG_CLS(si)(u8(cell(0))) * SIG_OBJ(si)(u8(cell(1)));
            state <= S_THR;

          when S_THR =>
            if score >= SCORE_THRESH then
              state <= S_DEC2;
            else
              state <= S_NEXT;
            end if;

          when S_DEC2 =>
            o0 := resize(BOX_OFF(si)(u8(cell(2))), 24);
            o1 := resize(BOX_OFF(si)(u8(cell(3))), 24);
            e2 := signed(resize(BOX_EXP(si)(u8(cell(4))), 24));
            e3 := signed(resize(BOX_EXP(si)(u8(cell(5))), 24));
            cx <= shift_left(to_signed(cc * 16, 24) + o0, SHFT(si));
            cy <= shift_left(to_signed(r * 16, 24) + o1, SHFT(si));
            hw <= shift_right(shift_left(e2, SHFT(si)), 1);
            hh <= shift_right(shift_left(e3, SHFT(si)), 1);
            j <= 0;
            supp <= '0';
            ov <= (others => '0');
            first_free <= -1;
            first_ov <= -1;
            min_i <= -1;
            state <= S_N1;

          when S_N1 =>                             -- finish the candidate box
            cand.valid <= '1';
            cand.x1 <= clamp7(shift_right(cx - hw, 4), NN_W-1);
            cand.y1 <= clamp7(shift_right(cy - hh, 4), NN_H-1);
            cand.x2 <= clamp7(shift_right(cx + hw, 4), NN_W-1);
            cand.y2 <= clamp7(shift_right(cy + hh, 4), NN_H-1);
            cand.score <= score;
            state <= S_N2;

          when S_N2 =>
            if cand.x2 < slots(j).x2 then hi2 := cand.x2; else hi2 := slots(j).x2; end if;
            if cand.x1 > slots(j).x1 then lo := cand.x1; else lo := slots(j).x1; end if;
            if hi2 > lo then iw <= resize(hi2 - lo, 8); else iw <= (others => '0'); end if;
            if cand.y2 < slots(j).y2 then hi2 := cand.y2; else hi2 := slots(j).y2; end if;
            if cand.y1 > slots(j).y1 then lo := cand.y1; else lo := slots(j).y1; end if;
            if hi2 > lo then ih <= resize(hi2 - lo, 8); else ih <= (others => '0'); end if;
            area_b <= area(slots(j));
            state <= S_NB;

          when S_NB =>
            inter := iw * ih;
            lhs := resize(resize(inter, 20) * 13, 20);
            rhs := resize((resize(area(cand), 20) + resize(area_b, 20)) * 3, 20);
            ovj := slots(j).valid = '1' and lhs > rhs;
            if ovj then
              ov(j) <= '1';
              if first_ov < 0 then first_ov <= j; end if;
              if slots(j).score >= cand.score then supp <= '1'; end if;
            end if;
            if slots(j).valid = '0' then
              if first_free < 0 then first_free <= j; end if;
            elsif min_i < 0 or slots(j).score < min_s then
              min_i <= j;
              min_s <= slots(j).score;
            end if;
            if j = MAX_BOXES-1 then
              state <= S_NEXT;
              pend <= '1';
            else
              j <= j + 1;
              state <= S_N2;
            end if;

          when S_NEXT =>
            if pend = '1' then                     -- apply the NMS decision
              pend <= '0';
              if supp = '0' then
                if first_ov >= 0 then
                  for i in 0 to MAX_BOXES-1 loop
                    if ov(i) = '1' then slots(i) <= SLOT_NONE; end if;
                  end loop;
                  slots(first_ov) <= cand;
                elsif first_free >= 0 then
                  slots(first_free) <= cand;
                elsif cand.score > min_s then
                  slots(min_i) <= cand;
                end if;
              end if;
            end if;
            if cc = COLS(si) - 1 then
              cc <= 0;
              if r = ROWS(si) - 1 then
                r <= 0;
                idx <= 0;
                if si = 2 then
                  state <= S_OUT;
                else
                  si <= si + 1;
                  state <= S_CELL;
                end if;
              else
                r <= r + 1;
                idx <= idx + 1;
                state <= S_CELL;
              end if;
            else
              cc <= cc + 1;
              idx <= idx + 1;
              state <= S_CELL;
            end if;

          when S_OUT =>
            n := 0;
            for i in 0 to MAX_BOXES-1 loop
              boxes_r(i).valid <= slots(i).valid;
              boxes_r(i).x1 <= resize(resize(slots(i).x1, 10) * 5, 10);
              boxes_r(i).y1 <= resize(resize(slots(i).y1, 10) * 5, 10);
              boxes_r(i).x2 <= resize(resize(slots(i).x2, 10) * 5, 10) + 4;
              boxes_r(i).y2 <= resize(resize(slots(i).y2, 10) * 5, 10) + 4;
              if slots(i).valid = '1' then n := n + 1; end if;
            end loop;
            nb_r <= n;
            busy_r <= '0';
            done_r <= '1';
            state <= S_IDLE;
        end case;
      end if;
    end if;
  end process;
end architecture;
