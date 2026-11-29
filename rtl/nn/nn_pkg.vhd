-- Types for the neural-network engine. The per-layer table itself is
-- generated into rtl/nn/gen/nn_config_pkg.vhd by python/export_vhdl.py.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package nn_pkg is
  constant OP_CONV  : natural := 0;   -- gather + dot product (1x1, or 3x3 stride 2 stem)
  constant OP_DW    : natural := 1;   -- depthwise 3x3, optional ReLU / fused 2x2 max-pool
  constant OP_ADDUP : natural := 2;   -- out = a + upsample2x(b)

  -- Tensors are HWC in SRAM: addr = base + ((y*W + x) * C) + c, with W and C
  -- powers of two, so lw_* = log2(W) and lc_* = log2(C).
  type layer_cfg_t is record
    op       : natural range 0 to 3;
    in_base  : natural range 0 to 2**19-1;
    in2_base : natural range 0 to 2**19-1;   -- ADDUP: low-res input b; DW: un-pooled output
    out_base : natural range 0 to 2**19-1;
    lw_in    : natural range 0 to 7;
    h_in     : natural range 0 to 127;
    lc_in    : natural range 0 to 6;
    lw_out   : natural range 0 to 7;
    h_out    : natural range 0 to 127;
    lc_out   : natural range 0 to 6;
    k3       : boolean;   -- CONV: 3x3 kernel (else 1x1)
    stride2  : boolean;   -- CONV: stride 2
    relu     : boolean;
    in_u     : boolean;   -- input tensor is uint8 (else int8)
    out_u    : boolean;   -- output tensor is uint8 (else int8)
    pool     : boolean;   -- DW: fused 2x2 max-pool
    full_en  : boolean;   -- DW+pool: also write the un-pooled tensor to in2_base
    kwords   : natural range 0 to 15;          -- CONV: 64-bit weight words per output channel
    w_base   : natural range 0 to 2**14-1;     -- CONV: PW_ROM word, DW: DW_ROM byte
    p_base   : natural range 0 to 2**12-1;     -- PARAM_ROM index of output channel 0
  end record;
  type layer_cfg_array_t is array (natural range <>) of layer_cfg_t;
  type nat_array_t is array (natural range <>) of natural;

  -- base + (((y << lw) + x) << lc) + c
  function tensor_addr(base : natural; y, x : natural; lw, lc : natural; c : natural)
    return unsigned;
end package;

package body nn_pkg is
  function tensor_addr(base : natural; y, x : natural; lw, lc : natural; c : natural)
    return unsigned is
    variable pix : unsigned(18 downto 0);
  begin
    pix := shift_left(to_unsigned(y, 19), lw) + to_unsigned(x, 19);
    return to_unsigned(base, 19) + shift_left(pix, lc) + to_unsigned(c, 19);
  end function;
end package body;
