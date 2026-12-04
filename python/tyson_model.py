"""
Bit-exact Python model of Tyson's NN engine (tyson_nn/).

It reads the layer table from tyson_nn/layer_cfg_pkg.vhd and the weights from
tyson_nn/weights.coe and tyson_nn/bias_rq.coe, and repeats the integer math of
convEngine.vhd layer by layer. Use it to make golden vectors for the VHDL
testbench and to check the network's detections against the float ONNX model.

fmap layout (same as the RAM in nn.vhd): one 64-bit word = 8 int8 lanes,
tensors are HWC with ceil(C/8) words per pixel. The input image holds two
pixels per word: lanes 0-2 = B,G,R of the even pixel, lanes 4-6 = the odd
pixel, stored as value-128.
"""
import math
import os
import re
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
TYSON = os.path.join(HERE, '..', 'tyson_nn')
NN_W, NN_H = 128, 96
IN_BASE = 6144
FMAP_DEPTH = 12288
OPS = {0: 'STEM', 1: 'CONV1X1', 2: 'DW3X3', 3: 'MAXPOOL2', 4: 'UPADD'}


def read_coe(path):
    txt = open(path).read()
    body = txt.split('memory_initialization_vector=')[1]
    words = [w.strip() for w in body.replace(';', ',').split(',') if w.strip()]
    return [int(w, 16) for w in words]


def word_lanes(w):
    """64-bit int -> 8 int8 lanes (lane 0 = bits 7:0)."""
    return np.array([((w >> (8 * k)) & 0xFF) for k in range(8)], np.uint8).view(np.int8).astype(np.int64)


def parse_cfg(path=os.path.join(TYSON, 'layer_cfg_pkg.vhd')):
    layers = []
    for line in open(path):
        m = re.match(r'\s*(\d+) => \((.*)\),?\s*$', line)
        if not m:
            continue
        d = {}
        for k, v in re.findall(r'(\w+) => to_(?:un)?signed\((-?\d+), \d+\)', m.group(2)):
            d[k] = int(v)
        layers.append(d)
    return layers


def bias_fields(w):
    def sx(v, bits):
        return v - (1 << bits) if v & (1 << (bits - 1)) else v
    return dict(bias=sx(w & 0xFFFFFF, 24), m0=(w >> 24) & 0x3FFFF, shift=(w >> 42) & 0x3F,
                yzp=sx((w >> 48) & 0xFF, 8), xzp=sx((w >> 56) & 0xFF, 8))


def requant(acc, m0, sh, yzp):
    """acc*m0, round half up, arithmetic shift, + yzp, saturate (convEngine R1/R2).
    acc is 32-bit and m0 18-bit, so the product fits in int64."""
    acc = np.asarray(acc, np.int64)
    sh = np.broadcast_to(np.asarray(sh, np.int64), acc.shape)
    p = acc * np.asarray(m0, np.int64)
    rnd = np.where(sh > 0, np.left_shift(1, np.maximum(sh - 1, 0)), 0)
    v = np.right_shift(p + rnd, sh)
    return np.clip(v + yzp, -128, 127)


class TysonNN:
    def __init__(self):
        self.cfg = parse_cfg()
        self.W = read_coe(os.path.join(TYSON, 'weights.coe'))
        self.B = read_coe(os.path.join(TYSON, 'bias_rq.coe'))

    # -- fmap memory helpers ----------------------------------------------
    @staticmethod
    def store(mem, addr, t):
        """t: HxWxC int -> words at addr (HWC, ceil(C/8) words per pixel)."""
        H, Wd, C = t.shape
        wpp = (C + 7) // 8
        pad = np.zeros((H, Wd, wpp * 8), np.int64)
        pad[..., :C] = t
        mem[addr:addr + H * Wd * wpp] = pad.reshape(-1, 8)

    @staticmethod
    def load(mem, addr, H, Wd, C):
        wpp = (C + 7) // 8
        return mem[addr:addr + H * Wd * wpp].reshape(H, Wd, wpp * 8)[..., :C].copy()

    def bias_words(self, L):
        return [bias_fields(self.B[L['bias_base'] + i]) for i in range(L['n_bias'])]

    def weights(self, L, inner, ngroups):
        """-> array [ngroups*8 out channels, inner] of int8 weights."""
        w = np.zeros((ngroups * 8, inner), np.int64)
        for g in range(ngroups):
            for k in range(inner):
                w[g * 8:(g + 1) * 8, k] = word_lanes(self.W[L['wgt_base'] + g * inner + k])
        return w

    # -- one image ----------------------------------------------------------
    def run(self, bgr_u8, keep=False):
        """bgr_u8: 96x128x3 uint8. Returns dict of head tensors (and all
        layer outputs if keep)."""
        mem = np.zeros((FMAP_DEPTH, 8), np.int64)
        x = bgr_u8.astype(np.int64) - 128                       # 96x128x3
        words = np.zeros((NN_H, NN_W // 2, 8), np.int64)
        words[:, :, 0:3] = x[:, 0::2]
        words[:, :, 4:7] = x[:, 1::2]
        mem[IN_BASE:IN_BASE + NN_H * NN_W // 2] = words.reshape(-1, 8)
        outs = []
        heads = {}
        for i, L in enumerate(self.cfg):
            op = OPS[L['op']]
            Hi, Wi, Ci, Co = L['h_in'], L['w_in'], L['c_in'], L['c_out']
            Ho, Wo = L['h_out'], L['w_out']
            ng = (Co + 7) // 8
            if op == 'STEM':
                img = np.zeros((Hi, Wi, 3), np.int64)
                w2 = mem[IN_BASE:IN_BASE + Hi * Wi // 2].reshape(Hi, Wi // 2, 8)
                img[:, 0::2] = w2[..., 0:3]
                img[:, 1::2] = w2[..., 4:7]
                bw = self.bias_words(L)
                W = self.weights(L, 27, ng)[:Co].reshape(Co, 3, 3, 3)   # [co, ky, kx, ic]
                xz = img - L['x_zp']
                xp = np.pad(xz, ((1, 1), (1, 1), (0, 0)))               # pad -> xs = 0
                acc = np.zeros((Ho, Wo, Co), np.int64) + np.array([b['bias'] for b in bw])
                for ky in range(3):
                    for kx in range(3):
                        patch = xp[ky:ky + 2 * Ho:2, kx:kx + 2 * Wo:2, :]
                        acc += patch @ W[:, ky, kx, :].T
                y = self._rq(acc, bw)
            elif op == 'CONV1X1':
                t = self.load(mem, L['in_addr'], Hi, Wi, Ci)
                bw = self.bias_words(L)
                W = self.weights(L, Ci, ng)[:Co]
                acc = (t - L['x_zp']) @ W.T + np.array([b['bias'] for b in bw])
                y = self._rq(acc, bw)
            elif op == 'DW3X3':
                t = self.load(mem, L['in_addr'], Hi, Wi, Ci)
                bw = self.bias_words(L)
                W = self.weights(L, 9, ng)[:Co].reshape(Co, 3, 3)
                xz = t - np.array([b['xzp'] for b in bw])
                xp = np.pad(xz, ((1, 1), (1, 1), (0, 0)))
                acc = np.zeros((Ho, Wo, Co), np.int64) + np.array([b['bias'] for b in bw])
                for ky in range(3):
                    for kx in range(3):
                        acc += xp[ky:ky + Ho, kx:kx + Wo, :] * W[:, ky, kx]
                y = self._rq(acc, bw)
            elif op == 'MAXPOOL2':
                t = self.load(mem, L['in_addr'], Hi, Wi, Ci)
                y = t[:Ho * 2, :Wo * 2].reshape(Ho, 2, Wo, 2, Ci).max(axis=(1, 3))
            else:  # UPADD
                a = self.load(mem, L['in_addr'], Hi, Wi, Ci)
                b = self.load(mem, L['in2_addr'], Hi // 2, Wi // 2, Ci)
                b = b.repeat(2, 0).repeat(2, 1)
                acc = (a - L['add_zp1']) * L['add_m1'] + (b - L['add_zp2']) * L['add_m2']
                y = requant(acc, 1, L['add_shift'], L['y_zp'])
            self.store(mem, L['out_addr'], y)
            if keep:
                outs.append(y.copy())
            if op == 'DW3X3' and Co == 8:
                heads[{4: 32, 8: 16}.get(Wo, 8)] = y.copy()
        return heads, outs

    @staticmethod
    def _rq(acc, bw):
        m0 = np.array([b['m0'] for b in bw])
        sh = np.array([b['shift'] for b in bw])
        yz = np.array([b['yzp'] for b in bw])
        return requant(acc, m0, sh, yz)


# ---------------------------------------------------------------------------
# Post-processing (bit-exact with rtl/tyson/tyson_post.vhd)
# ---------------------------------------------------------------------------
STRIDES = (8, 16, 32)
MAX_BOXES = 8
BOX_FRAC = 4

SCORE_THR = 0.6      # same as OpenCV's FaceDetectorYN default


def read_head_quant(path=os.path.join(TYSON, 'manifest.csv')):
    """Head output scales/zero points from Tyson's manifest.csv:
    {stride: {'cls': (scale, zp), 'obj': ..., 'bbox': ...}} with
    real value = scale * (q - zp)."""
    import csv
    out = {}
    for row in csv.DictReader(open(path)):
        notes = row.get('notes') or ''
        m = re.match(r'HEAD stride (\d+) channels: (.*?) \|', notes)
        if not m:
            continue
        q = {}
        for kind, sc, zp in re.findall(r'ch\d=(\w+)\[\d\] scale=([\d.e-]+) zp=(-?\d+)', m.group(2)):
            q[kind] = (float(sc), int(zp))
        out[int(m.group(1))] = q
    return out


def build_luts(hq=None, score_thr=SCORE_THR):
    """Per-stride LUTs indexed by the head byte (0..255 = int8 two's complement)."""
    hq = hq or read_head_quant()
    q = np.arange(256)
    q = np.where(q >= 128, q - 256, q)
    luts = {'thr': int(math.ceil(score_thr ** 2 * 255 * 255))}
    for st in STRIDES:
        real = lambda kind: hq[st][kind][0] * (q - hq[st][kind][1])
        sig = lambda v: np.round(255 / (1 + np.exp(-v))).astype(int)
        luts[st] = dict(sig_cls=sig(real('cls')), sig_obj=sig(real('obj')),
                        off=np.clip(np.round(real('bbox') * 16), -2048, 2047).astype(int),
                        exp=np.clip(np.round(np.exp(real('bbox')) * 16), 0, 65535).astype(int))
    return luts


def postprocess(heads, luts):
    """heads: {stride: HxWx8 int8}. Returns MAX_BOXES slots (x1,y1,x2,y2,score)
    in 128x96 coordinates, or None."""
    from yunet_model import _nms_insert
    slots = [None] * MAX_BOXES
    for st in STRIDES:
        L = luts[st]
        H = heads[st]
        rows, cols = H.shape[:2]
        sh = int(np.log2(st))
        for r in range(rows):
            for c in range(cols):
                v = [int(t) & 0xFF for t in H[r, c]]
                score = int(L['sig_cls'][v[0]]) * int(L['sig_obj'][v[1]])
                if score < luts['thr']:
                    continue
                o0 = int(L['off'][v[2]]); o1 = int(L['off'][v[3]])
                e2 = int(L['exp'][v[4]]); e3 = int(L['exp'][v[5]])
                cx = ((c << BOX_FRAC) + o0) << sh
                cy = ((r << BOX_FRAC) + o1) << sh
                hw = (e2 << sh) >> 1
                hh = (e3 << sh) >> 1
                x1 = min(max((cx - hw) >> BOX_FRAC, 0), NN_W - 1)
                y1 = min(max((cy - hh) >> BOX_FRAC, 0), NN_H - 1)
                x2 = min(max((cx + hw) >> BOX_FRAC, 0), NN_W - 1)
                y2 = min(max((cy + hh) >> BOX_FRAC, 0), NN_H - 1)
                _nms_insert(slots, (x1, y1, x2, y2, score))
    return slots
