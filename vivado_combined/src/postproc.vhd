-- YuNet post-processing: score, threshold, box decode and a small NMS.
-- Bit-exact with postprocess_int() in python/yunet_model.py.
--
-- For every cell of the stride 8/16/32 grids:
--   score = SIG_CLS[cls] * SIG_OBJ[obj]           (0..65025, ~ (sqrt score)^2 * 65025)
--   if score >= SCORE_THRESH:
--     cx = ((col<<4) + BOX_OFF[b0]) << log2(stride)        (Q.4)
--     w/2 = (BOX_EXP[b2] << log2(stride)) >> 1
--     x1 = clamp((cx - w/2) >> 4), x2 = clamp((cx + w/2) >> 4), same for y
--     NMS insert into MAX_BOXES slots (IoU > 0.3 <=> 13*inter > 3*(areaA+areaB)):
--       suppressed if it overlaps a kept box with score >= its own;
--       else it replaces every kept box it overlaps, else takes the first
--       free slot, else replaces the lowest-scoring box if it beats it.
-- Output boxes are in VGA coordinates (x*5, 640x480).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.fpga_pkg.all;
use work.nn_config_pkg.all;
use work.post_lut_pkg.all;

entity postproc is
  port (
    clk   : in  std_logic;
    rst   : in  std_logic;
    start : in  std_logic;
    busy  : out std_logic;
    done  : out std_logic;
    boxes : out box_array_t;           -- updated when done pulses
    num_boxes : out natural range 0 to MAX_BOXES;
    m_req   : out std_logic;
    m_addr  : out sram_addr_t;
    m_ack   : in  std_logic;
    m_rdata : in  byte_t
  );
end entity;

architecture rtl of postproc is
  constant NN_W : natural := 128;
  constant NN_H : natural := 96;
  type nat3_t is array (0 to 2) of natural;
  constant ROWS : nat3_t := (12, 6, 3);
  constant COLS : nat3_t := (16, 8, 4);
  constant SHFT : nat3_t := (3, 4, 5);

  subtype c7_t is unsigned(6 downto 0);
  type slot_t is record
    valid : std_logic;
    x1, y1, x2, y2 : c7_t;
    score : unsigned(15 downto 0);
  end record;
  type slots_t is array (0 to MAX_BOXES-1) of slot_t;
  constant SLOT_NONE : slot_t := (valid => '0', score => (others => '0'), others => (others => '0'));

  type state_t is (S_IDLE, S_CELL, S_RCLS, S_ROBJ, S_SCORE, S_RBOX, S_DEC1, S_DEC2,
                   S_N1, S_N2, S_NB, S_NEXT, S_OUT);
  signal state : state_t := S_IDLE;
  signal si : natural range 0 to 2 := 0;
  signal r  : natural range 0 to 15 := 0;
  signal cc : natural range 0 to 15 := 0;
  signal k  : natural range 0 to 3 := 0;
  signal idx : natural range 0 to 255 := 0;
  signal cls_b, obj_b : byte_t := (others => '0');
  type bb_t is array (0 to 3) of byte_t;
  signal bb : bb_t := (others => (others => '0'));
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

  signal req_r, busy_r, done_r : std_logic := '0';
  signal addr_r : unsigned(SRAM_AW-1 downto 0) := (others => '0');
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
begin
  m_req <= req_r;
  m_addr <= std_logic_vector(addr_r);
  busy <= busy_r;
  done <= done_r;
  boxes <= boxes_r;
  num_boxes <= nb_r;

  process(clk)
    variable lo, hi2 : unsigned(6 downto 0);
    variable d : signed(8 downto 0);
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
        req_r <= '0';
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
            addr_r <= to_unsigned(HEAD_CLS_BASE(si) + idx, SRAM_AW);
            req_r <= '1';
            state <= S_RCLS;

          when S_RCLS =>
            if m_ack = '1' then
              cls_b <= m_rdata;
              addr_r <= to_unsigned(HEAD_OBJ_BASE(si) + idx, SRAM_AW);
              state <= S_ROBJ;
            end if;

          when S_ROBJ =>
            if m_ack = '1' then
              req_r <= '0';
              obj_b <= m_rdata;
              state <= S_SCORE;
            end if;

          when S_SCORE =>
            score <= unsigned(SIG_CLS(to_integer(unsigned(cls_b)))) *
                     unsigned(SIG_OBJ(to_integer(unsigned(obj_b))));
            state <= S_DEC1;                       -- S_DEC1 checks the threshold first

          when S_DEC1 =>
            if score >= SCORE_THRESH then
              addr_r <= to_unsigned(HEAD_BBOX_BASE(si) + idx * 4, SRAM_AW);
              req_r <= '1';
              k <= 0;
              state <= S_RBOX;
            else
              state <= S_NEXT;
            end if;

          when S_RBOX =>
            if m_ack = '1' then
              bb(k) <= m_rdata;
              if k = 3 then
                req_r <= '0';
                state <= S_DEC2;
              else
                k <= k + 1;
                addr_r <= addr_r + 1;
              end if;
            end if;

          when S_DEC2 =>
            -- decode (registered); clamp happens in S_N1 setup below
            o0 := resize(signed(BOX_OFF(to_integer(unsigned(bb(0))))), 24);
            o1 := resize(signed(BOX_OFF(to_integer(unsigned(bb(1))))), 24);
            e2 := signed(resize(unsigned(BOX_EXP(to_integer(unsigned(bb(2))))), 24));
            e3 := signed(resize(unsigned(BOX_EXP(to_integer(unsigned(bb(3))))), 24));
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
            -- intersection with slot j (one slot per two cycles: S_N2 -> S_NB)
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
              state <= S_NEXT;                     -- S_NEXT applies the decision first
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
            -- next cell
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
