"""
YuNet face detector: ONNX parser, float reference, INT8 quantizer and a
bit-exact integer model of the FPGA hardware.

Everything the hardware does (input loader, conv engine, post-processing)
has a matching function here.  If you change the integer math in the RTL,
change it here too, then regenerate the VHDL packages and test vectors with
export_vhdl.py.

Tensor layout everywhere: HWC (height, width, channels), channel-last,
which is also the byte layout in SRAM.
"""
import math
import numpy as np
import onnx
from onnx import numpy_helper

# ---------------------------------------------------------------------------
# Fixed system dimensions (must match rtl/common/fpga_pkg.vhd)
# ---------------------------------------------------------------------------
FRAME_W, FRAME_H = 160, 120      # camera frame (QQVGA RGB565)
NN_W, NN_H = 128, 96             # network input (divisible by 32)
NN_IN_C = 4                      # B, G, R, 0  (padded to a power of two)
STRIDES = (8, 16, 32)

# ---------------------------------------------------------------------------
# 1. ONNX -> IR
# ---------------------------------------------------------------------------
# IR op types (match OP_* constants in rtl/nn/nn_pkg.vhd)
CONV, DW, ADDUP = 0, 1, 2


def parse_onnx(path):
    """Turn the YuNet ONNX graph into a short list of hardware ops.

    CONV : gather-and-dot conv. k=1 (pointwise) or k=3/stride 2 (stem)
    DW   : depthwise 3x3 stride 1 pad 1, optional ReLU, optional fused 2x2
           max-pool (optionally also writing the un-pooled tensor)
    ADDUP: out = a + nearest_upsample_2x(b)
    The keypoint (kps) heads are dropped because the boxes don't need them.
    """
    m = onnx.load(path)
    g = m.graph
    inits = {i.name: numpy_helper.to_array(i).astype(np.float64) for i in g.initializer}
    consumers = {}
    for n in g.node:
        for i in n.input:
            consumers.setdefault(i, []).append(n)
    producer = {o: n for n in g.node for o in n.output}

    def attrs(n):
        return {a.name: onnx.helper.get_attribute_value(a) for a in n.attribute}

    ops = []
    upsampled = {}   # resize output -> resize input
    for n in g.node:
        if n.op_type == 'Conv':
            a = attrs(n)
            W = inits[n.input[1]]
            b = inits[n.input[2]] if len(n.input) > 2 else np.zeros(W.shape[0])
            k = a['kernel_shape'][0]
            s = a['strides'][0]
            grp = a.get('group', 1)
            cout, cin_g = W.shape[0], W.shape[1]
            out = n.output[0]
            relu = False
            pool = False
            out_full = None
            cons = consumers.get(out, [])
            if len(cons) == 1 and cons[0].op_type == 'Relu':
                relu = True
                out = cons[0].output[0]
                cons = consumers.get(out, [])
                mp = [c for c in cons if c.op_type == 'MaxPool']
                if mp:
                    pool = True
                    others = [c for c in cons if c.op_type != 'MaxPool']
                    if others:
                        out_full = out
                    out = mp[0].output[0]
            if k == 1:
                op = dict(type=CONV, k=1, s=1, W=W[:, :, 0, 0], b=b, relu=relu)
            elif k == 3 and s == 2 and grp == 1:
                op = dict(type=CONV, k=3, s=2, W=W, b=b, relu=relu)
            elif k == 3 and s == 1 and cin_g == 1 and (grp == cout):
                op = dict(type=DW, W=W[:, 0], b=b, relu=relu, pool=pool, out_full=out_full)
            else:
                raise ValueError('unsupported conv %s' % n.name)
            if op['type'] == CONV:
                assert not pool
            op['in'] = n.input[0]
            op['out'] = out
            op['name'] = n.output[0]
            ops.append(op)
        elif n.op_type == 'Resize':
            upsampled[n.output[0]] = n.input[0]
        elif n.op_type == 'Add':
            x, y = n.input
            if y in upsampled:
                a_, b_ = x, upsampled[y]
            else:
                a_, b_ = y, upsampled[x]
            ops.append(dict(type=ADDUP, a=a_, b=b_, out=n.output[0], name=n.output[0]))

    # Map graph outputs (cls_8, obj_16, bbox_32, ...) back to head tensors
    heads = {}
    for o in g.output:
        name = o.name
        kind, st = name.split('_')
        if kind == 'kps':
            continue
        t = name
        while producer[t].op_type in ('Sigmoid', 'Reshape', 'Transpose'):
            t = producer[t].input[0]
        heads[(kind, int(st))] = t

    # Prune ops that don't feed a kept head
    needed = set(heads.values())
    kept = []
    for op in reversed(ops):
        outs = {op['out']} | ({op['out_full']} if op.get('out_full') else set())
        if outs & needed:
            kept.append(op)
            if op['type'] == ADDUP:
                needed |= {op['a'], op['b']}
            else:
                needed.add(op['in'])
    kept.reverse()
    # an out_full that nobody needs is dropped
    for op in kept:
        if op.get('out_full') and op['out_full'] not in needed:
            op['out_full'] = None
    graph_input = g.input[0].name
    return kept, heads, graph_input


# ---------------------------------------------------------------------------
# 2. Float reference
# ---------------------------------------------------------------------------
def _pad1(x):
    return np.pad(x, ((1, 1), (1, 1), (0, 0)))


def f_conv(x, op):
    if op['k'] == 1:
        y = x @ op['W'].T + op['b']
    else:
        W = op['W']                       # (Cout, Cin, 3, 3)
        s = op['s']
        H, Wd, _ = x.shape
        Ho, Wo = (H + 2 - 3) // s + 1, (Wd + 2 - 3) // s + 1
        xp = _pad1(x)
        y = np.zeros((Ho, Wo, W.shape[0])) + op['b']
        for ky in range(3):
            for kx in range(3):
                patch = xp[ky:ky + s * Ho:s, kx:kx + s * Wo:s, :]
                y += patch @ W[:, :, ky, kx].T
    return np.maximum(y, 0) if op['relu'] else y


def f_dw(x, op):
    W = op['W']                           # (C, 3, 3)
    H, Wd, C = x.shape
    xp = _pad1(x)
    y = np.zeros_like(x) + op['b']
    for ky in range(3):
        for kx in range(3):
            y += xp[ky:ky + H, kx:kx + Wd, :] * W[:, ky, kx]
    if op['relu']:
        y = np.maximum(y, 0)
    return y


def maxpool2(y):
    H, W, C = y.shape
    return y[:H // 2 * 2, :W // 2 * 2].reshape(H // 2, 2, W // 2, 2, C).max(axis=(1, 3))


def upsample2(b):
    return b.repeat(2, axis=0).repeat(2, axis=1)


def run_float(ops, graph_input, img):
    """img: HxWx3 float BGR in 0..255 (exactly what OpenCV feeds YuNet)."""
    T = {graph_input: img.astype(np.float64)}
    for op in ops:
        if op['type'] == CONV:
            T[op['out']] = f_conv(T[op['in']], op)
        elif op['type'] == DW:
            y = f_dw(T[op['in']], op)
            if op['pool']:
                if op['out_full']:
                    T[op['out_full']] = y
                T[op['out']] = maxpool2(y)
            else:
                T[op['out']] = y
        else:
            T[op['out']] = T[op['a']] + upsample2(T[op['b']])
    return T


def postprocess_float(T, heads, w, h, score_thr=0.6, nms_thr=0.3, top_k=50):
    """Same decode as OpenCV's FaceDetectorYN (float). Returns [x,y,w,h,score]."""
    sig = lambda v: 1 / (1 + np.exp(-v))
    dets = []
    for st in STRIDES:
        cls = sig(T[heads[('cls', st)]][..., 0])
        obj = sig(T[heads[('obj', st)]][..., 0])
        bb = T[heads[('bbox', st)]]
        rows, cols = cls.shape
        for r in range(rows):
            for c in range(cols):
                sc = math.sqrt(min(max(cls[r, c], 0), 1) * min(max(obj[r, c], 0), 1))
                if sc < score_thr:
                    continue
                cx = (c + bb[r, c, 0]) * st
                cy = (r + bb[r, c, 1]) * st
                bw = math.exp(bb[r, c, 2]) * st
                bh = math.exp(bb[r, c, 3]) * st
                dets.append([cx - bw / 2, cy - bh / 2, bw, bh, sc])
    dets.sort(key=lambda d: -d[4])
    keep = []
    for d in dets:
        ok = True
        for k in keep:
            if _iou_xywh(d, k) > nms_thr:
                ok = False
                break
        if ok:
            keep.append(d)
        if len(keep) >= top_k:
            break
    return keep


def _iou_xywh(a, b):
    ax2, ay2, bx2, by2 = a[0] + a[2], a[1] + a[3], b[0] + b[2], b[1] + b[3]
    iw = max(0, min(ax2, bx2) - max(a[0], b[0]))
    ih = max(0, min(ay2, by2) - max(a[1], b[1]))
    inter = iw * ih
    return inter / (a[2] * a[3] + b[2] * b[3] - inter + 1e-9)


# ---------------------------------------------------------------------------
# 3. Camera frame + input loader (bit-exact with rtl/nn/nn_input_loader.vhd)
# ---------------------------------------------------------------------------
def bgr_to_rgb565_frame(img_bgr):
    """Resize any BGR image to the 160x120 camera frame and pack to RGB565
    bytes in OV7670 order (byte0 = RRRRRGGG, byte1 = GGGBBBBB)."""
    import cv2
    f = cv2.resize(img_bgr, (FRAME_W, FRAME_H), interpolation=cv2.INTER_AREA).astype(np.uint16)
    b, g, r = f[..., 0] >> 3, f[..., 1] >> 2, f[..., 2] >> 3
    word = (r << 11) | (g << 5) | b
    out = np.zeros((FRAME_H, FRAME_W, 2), np.uint8)
    out[..., 0] = word >> 8
    out[..., 1] = word & 0xFF
    return out


def load_nn_input(frame565):
    """160x120 RGB565 frame -> 128x96x4 uint8 (B,G,R,0). Nearest-neighbour
    resize with src = (dst*5) >> 2, and 5/6-bit to 8-bit expansion by bit
    replication."""
    out = np.zeros((NN_H, NN_W, NN_IN_C), np.uint8)
    for y in range(NN_H):
        sy = (y * 5) >> 2
        for x in range(NN_W):
            sx = (x * 5) >> 2
            hi, lo = int(frame565[sy, sx, 0]), int(frame565[sy, sx, 1])
            w = (hi << 8) | lo
            r5, g6, b5 = (w >> 11) & 31, (w >> 5) & 63, w & 31
            out[y, x, 0] = (b5 << 3) | (b5 >> 2)
            out[y, x, 1] = (g6 << 2) | (g6 >> 4)
            out[y, x, 2] = (r5 << 3) | (r5 >> 2)
    return out


def frame565_to_bgr(frame565):
    w = (frame565[..., 0].astype(np.uint16) << 8) | frame565[..., 1]
    r5, g6, b5 = (w >> 11) & 31, (w >> 5) & 63, w & 31
    return np.stack([(b5 << 3) | (b5 >> 2), (g6 << 2) | (g6 >> 4), (r5 << 3) | (r5 >> 2)], -1).astype(np.uint8)


# ---------------------------------------------------------------------------
# 4. Quantization
# ---------------------------------------------------------------------------
M_BITS = 15          # requant multiplier is in [2^14, 2^15)
ACC_BITS = 32


def _mult_shift(m):
    """Real multiplier m>0 -> (M, S) with M*2^-S ~= m, 2^14 <= M < 2^15."""
    if m <= 0:
        return 0, 1
    S = int(math.floor(math.log2((2 ** M_BITS - 1) / m)))
    M = int(round(m * 2 ** S))
    while M >= 2 ** M_BITS:
        S -= 1
        M = int(round(m * 2 ** S))
    if S < 1 or S > 47:
        raise ValueError('requant shift out of range: m=%g S=%d' % (m, S))
    return M, S


def calibrate(ops, graph_input, images_u8):
    """images_u8: list of 96x128x4 uint8 network inputs. Returns max |t|."""
    mx = {}
    for im in images_u8:
        T = run_float(ops, graph_input, im[..., :3].astype(np.float64))
        for k, v in T.items():
            mx[k] = max(mx.get(k, 0.0), float(np.abs(v).max()))
    return mx


def quantize(ops, heads, graph_input, tmax):
    """Returns (qops, info). Every tensor gets (scale, unsigned)."""
    unsigned = {graph_input: True}
    for op in ops:
        if op['type'] == ADDUP:
            assert unsigned[op['a']] and unsigned[op['b']]
            unsigned[op['out']] = True
        else:
            unsigned[op['out']] = op['relu']
            if op.get('out_full'):
                unsigned[op['out_full']] = op['relu']

    scale = {graph_input: 1.0}
    for k, v in tmax.items():
        if k == graph_input:
            continue
        qmax = 255.0 if unsigned.get(k, False) else 127.0
        scale[k] = max(v, 1e-6) / qmax
    # heads of the same kind share one scale so post-processing needs one LUT
    for kind in ('cls', 'obj', 'bbox'):
        s = max(scale[heads[(kind, st)]] for st in STRIDES)
        for st in STRIDES:
            scale[heads[(kind, st)]] = s
    # an un-pooled tensor and its pooled version must share a scale
    for op in ops:
        if op['type'] == DW and op.get('out_full'):
            s = max(scale[op['out']], scale[op['out_full']])
            scale[op['out']] = scale[op['out_full']] = s

    qops = []
    for op in ops:
        q = dict(op)
        if op['type'] == ADDUP:
            so = scale[op['out']]
            ma, mb = scale[op['a']] / so, scale[op['b']] / so
            Mx, S = _mult_shift(max(ma, mb))
            q['Ma'] = int(round(ma * 2 ** S))
            q['Mb'] = int(round(mb * 2 ** S))
            q['S'] = S
        else:
            W = op['W']
            cout = W.shape[0]
            wf = W.reshape(cout, -1)
            sw = np.abs(wf).max(axis=1) / 127.0
            sw[sw == 0] = 1.0
            wq = np.clip(np.round(wf / sw[:, None]), -127, 127).astype(np.int64)
            s_in = scale[op['in']]
            s_out = scale[op['out']]
            bq = np.round(op['b'] / (s_in * sw)).astype(np.int64)
            assert np.all(np.abs(bq) < 2 ** 30), 'bias overflow'
            MS = [_mult_shift(s_in * sw[o] / s_out) for o in range(cout)]
            q['Wq'] = wq.reshape(W.shape)
            q['bq'] = bq
            q['M'] = np.array([m for m, _ in MS], np.int64)
            q['S'] = np.array([s for _, s in MS], np.int64)
        q['in_u'] = unsigned[op['a'] if op['type'] == ADDUP else op['in']]
        q['out_u'] = unsigned[op['out']]
        qops.append(q)
    return qops, dict(scale=scale, unsigned=unsigned)


# ---------------------------------------------------------------------------
# 5. Bit-exact integer model of rtl/nn/nn_engine.vhd
# ---------------------------------------------------------------------------
def _requant_vec(acc, M, S, relu, out_u):
    """Vectorised requant along the last axis (per-channel M, S)."""
    acc = acc.astype(np.int64)
    # acc*M fits in int64 (|acc|<2^31, M<2^15)
    prod = acc * M + (np.int64(1) << (S - 1))
    y = prod >> S                      # numpy >> on int64 is arithmetic (floor)
    if relu:
        y = np.maximum(y, 0)
    lo, hi = (0, 255) if out_u else (-128, 127)
    return np.clip(y, lo, hi)


def i_conv(x, q):
    x = x.astype(np.int64)
    if q['k'] == 1:
        acc = x @ q['Wq'].T + q['bq']
    else:
        W = q['Wq']                                 # (Cout, Cin=3, 3, 3)
        s = q['s']
        H, Wd, C = x.shape
        Ho, Wo = (H - 1) // s + 1, (Wd - 1) // s + 1
        xp = _pad1(x)
        acc = np.zeros((Ho, Wo, W.shape[0]), np.int64) + q['bq']
        for ky in range(3):
            for kx in range(3):
                patch = xp[ky:ky + s * Ho:s, kx:kx + s * Wo:s, :W.shape[1]]
                acc += patch @ W[:, :, ky, kx].T
    assert np.abs(acc).max() < 2 ** 31
    return _requant_vec(acc, q['M'], q['S'], q['relu'], q['out_u'])


def i_dw(x, q):
    x = x.astype(np.int64)
    W = q['Wq']
    H, Wd, C = x.shape
    xp = _pad1(x)
    acc = np.zeros((H, Wd, C), np.int64) + q['bq']
    for ky in range(3):
        for kx in range(3):
            acc += xp[ky:ky + H, kx:kx + Wd, :] * W[:, ky, kx]
    assert np.abs(acc).max() < 2 ** 31
    return _requant_vec(acc, q['M'], q['S'], q['relu'], q['out_u'])


def run_int(qops, graph_input, x_u8):
    """x_u8: 96x128x4 uint8 from load_nn_input. Returns dict of int tensors."""
    T = {graph_input: x_u8.astype(np.int64)}
    for q in qops:
        if q['type'] == CONV:
            T[q['out']] = i_conv(T[q['in']], q)
        elif q['type'] == DW:
            y = i_dw(T[q['in']], q)
            if q['pool']:
                if q['out_full']:
                    T[q['out_full']] = y
                T[q['out']] = maxpool2(y)
            else:
                T[q['out']] = y
        else:
            a = T[q['a']].astype(np.int64)
            b = upsample2(T[q['b']]).astype(np.int64)
            acc = a * q['Ma'] + b * q['Mb'] + (1 << (q['S'] - 1))
            y = acc >> q['S']
            lo, hi = (0, 255) if q['out_u'] else (-128, 127)
            T[q['out']] = np.clip(y, lo, hi)
    return T


def dequant(T, info):
    return {k: v * info['scale'][k] for k, v in T.items() if k in info['scale']}


# ---------------------------------------------------------------------------
# 6. Bit-exact post-processing (rtl/post/postproc.vhd)
# ---------------------------------------------------------------------------
BOX_FRAC = 4         # boxes are computed in Q.4 fixed point
EXP_MAX = 65535
MAX_BOXES = 8


def build_post_luts(info, heads, score_thr=0.6):
    s_cls = info['scale'][heads[('cls', 8)]]
    s_obj = info['scale'][heads[('obj', 8)]]
    s_box = info['scale'][heads[('bbox', 8)]]
    q = np.arange(-128, 128)
    sig = lambda v: 1 / (1 + np.exp(-v))
    sig_cls = np.round(sig(q * s_cls) * 255).astype(int)
    sig_obj = np.round(sig(q * s_obj) * 255).astype(int)
    box_off = np.round(q * s_box * (1 << BOX_FRAC)).astype(int)
    box_exp = np.minimum(np.round(np.exp(q * s_box) * (1 << BOX_FRAC)), EXP_MAX).astype(int)
    thr = int(math.ceil(score_thr * score_thr * 255 * 255))
    # LUTs are indexed by the raw byte (two's complement), i.e. index = q & 0xFF
    def by_byte(arr):
        out = np.zeros(256, int)
        for v in range(-128, 128):
            out[v & 0xFF] = arr[v + 128]
        return out
    return dict(sig_cls=by_byte(sig_cls), sig_obj=by_byte(sig_obj),
                box_off=by_byte(box_off), box_exp=by_byte(box_exp), thr=thr,
                score_thr=score_thr)


def overlaps(a, b):
    """IoU > 0.3 test in integers: 13*inter > 3*(areaA + areaB)."""
    iw = max(0, min(a[2], b[2]) - max(a[0], b[0]))
    ih = max(0, min(a[3], b[3]) - max(a[1], b[1]))
    inter = iw * ih
    area_a = (a[2] - a[0]) * (a[3] - a[1])
    area_b = (b[2] - b[0]) * (b[3] - b[1])
    return 13 * inter > 3 * (area_a + area_b)


def postprocess_int(T, heads, luts):
    """Returns list of MAX_BOXES slots: None or (x1,y1,x2,y2,score) in
    128x96 network-input pixel coordinates."""
    slots = [None] * MAX_BOXES
    for st in STRIDES:
        cls = T[heads[('cls', st)]][..., 0]
        obj = T[heads[('obj', st)]][..., 0]
        bb = T[heads[('bbox', st)]]
        rows, cols = cls.shape
        sh = int(math.log2(st))
        for r in range(rows):
            for c in range(cols):
                score = int(luts['sig_cls'][int(cls[r, c]) & 0xFF]) * int(luts['sig_obj'][int(obj[r, c]) & 0xFF])
                if score < luts['thr']:
                    continue
                o0 = int(luts['box_off'][int(bb[r, c, 0]) & 0xFF])
                o1 = int(luts['box_off'][int(bb[r, c, 1]) & 0xFF])
                e2 = int(luts['box_exp'][int(bb[r, c, 2]) & 0xFF])
                e3 = int(luts['box_exp'][int(bb[r, c, 3]) & 0xFF])
                cx = ((c << BOX_FRAC) + o0) << sh
                cy = ((r << BOX_FRAC) + o1) << sh
                hw = (e2 << sh) >> 1
                hh = (e3 << sh) >> 1
                x1 = min(max((cx - hw) >> BOX_FRAC, 0), NN_W - 1)
                y1 = min(max((cy - hh) >> BOX_FRAC, 0), NN_H - 1)
                x2 = min(max((cx + hw) >> BOX_FRAC, 0), NN_W - 1)
                y2 = min(max((cy + hh) >> BOX_FRAC, 0), NN_H - 1)
                cand = (x1, y1, x2, y2, score)
                _nms_insert(slots, cand)
    return slots


def _nms_insert(slots, cand):
    suppressed = False
    ov = [False] * MAX_BOXES
    for j, k in enumerate(slots):
        if k is not None and overlaps(cand, k):
            ov[j] = True
            if k[4] >= cand[4]:
                suppressed = True
    if suppressed:
        return
    if any(ov):
        first = ov.index(True)
        for j in range(MAX_BOXES):
            if ov[j]:
                slots[j] = None
        slots[first] = cand
        return
    if None in slots:
        slots[slots.index(None)] = cand
        return
    # full: replace the lowest score (first one on ties) if the candidate beats it
    m = min(range(MAX_BOXES), key=lambda j: (slots[j][4], j))
    if cand[4] > slots[m][4]:
        slots[m] = cand


def boxes_to_vga(slots):
    """Network coords (128x96) -> VGA coords (640x480): x5."""
    return [None if s is None else (s[0] * 5, s[1] * 5, s[2] * 5 + 4, s[3] * 5 + 4, s[4]) for s in slots]


# ---------------------------------------------------------------------------
# 7. SRAM allocation for activation tensors
# ---------------------------------------------------------------------------
SRAM_FRAME_BASES = (0x00000, 0x10000, 0x20000)   # three RGB565 frame buffers
SRAM_NN_BASE = 0x30000
SRAM_SIZE = 0x80000
ALIGN = 16


def tensor_shapes(qops, graph_input):
    shp = {graph_input: (NN_H, NN_W, NN_IN_C)}
    for q in qops:
        if q['type'] == CONV:
            H, W, C = shp[q['in']]
            s = q['s']
            shp[q['out']] = ((H - 1) // s + 1, (W - 1) // s + 1, q['Wq'].shape[0])
        elif q['type'] == DW:
            H, W, C = shp[q['in']]
            if q['pool']:
                shp[q['out']] = (H // 2, W // 2, C)
                if q['out_full']:
                    shp[q['out_full']] = (H, W, C)
            else:
                shp[q['out']] = (H, W, C)
        else:
            shp[q['out']] = shp[q['a']]
    return shp


def allocate(qops, heads, graph_input):
    """First-fit allocation with liveness. Returns {tensor: base address}."""
    shp = tensor_shapes(qops, graph_input)
    birth, death = {graph_input: -1}, {}
    for i, q in enumerate(qops):
        ins = [q['a'], q['b']] if q['type'] == ADDUP else [q['in']]
        for t in ins:
            death[t] = max(death.get(t, -1), i)
        for t in [q['out']] + ([q['out_full']] if q.get('out_full') else []):
            birth[t] = i
            death.setdefault(t, i)
    for t in heads.values():
        death[t] = len(qops)          # kept for post-processing
    size = {t: int(np.prod(shp[t])) for t in birth}
    order = sorted(birth, key=lambda t: (birth[t], -size[t]))
    placed = {}
    for t in order:
        live = [(placed[u], placed[u] + size[u]) for u in placed
                if not (death[u] < birth[t] or death[t] < birth[u])]
        live.sort()
        addr = SRAM_NN_BASE
        for lo, hi in live:
            if addr + size[t] <= lo:
                break
            addr = max(addr, (hi + ALIGN - 1) // ALIGN * ALIGN)
        assert addr + size[t] <= SRAM_SIZE, 'out of SRAM'
        placed[t] = addr
    return placed, shp, size


def estimate_cycles(qops, shp, graph_input, rd=4, wr=4):
    """Rough cycle count of the sequential engine (for planning only)."""
    total = 0
    for q in qops:
        if q['type'] == CONV:
            Ho, Wo, Co = shp[q['out']]
            Ci = shp[q['in']][2]
            K = q['k'] * q['k'] * Ci
            kw = (K + 7) // 8
            total += Ho * Wo * (K * rd + Co * kw + 8 + Co * wr)
        elif q['type'] == DW:
            H, W, C = shp[q['in']]
            per = 9 * rd + 6 + (wr if (not q['pool'] or q['out_full']) else 0)
            total += H * W * C * per + (H * W * C // 4 * wr if q['pool'] else 0)
        else:
            H, W, C = shp[q['out']]
            total += H * W * C * (2 * rd + wr + 3)
    return total
