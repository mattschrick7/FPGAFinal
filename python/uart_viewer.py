#!/usr/bin/env python3
"""
PC side of the UART debug port (rtl/debug/debug_uart.vhd), 921600 8N1.

  python3 uart_viewer.py --port COM5              # live view: frame + boxes
  python3 uart_viewer.py --port /dev/ttyUSB1 --save frames/   # also save PNGs
  python3 uart_viewer.py --port COM5 --boxes      # only print box lists
  python3 uart_viewer.py --port COM5 --once out.png

Saved frames can be fed back into quantization calibration:
  python3 export_vhdl.py --calib-dir frames/

Also runs the bit-exact Python model on the received frame and draws its
boxes in a second colour, so you can tell a hardware bug from a model miss.
"""
import argparse
import os
import sys
import time

import numpy as np

try:
    import serial
except ImportError:
    sys.exit('pip install pyserial')

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
FRAME_W, FRAME_H = 160, 120


def read_exact(ser, n, timeout=5.0):
    buf = bytearray()
    t0 = time.time()
    while len(buf) < n:
        chunk = ser.read(n - len(buf))
        if chunk:
            buf += chunk
        elif time.time() - t0 > timeout:
            raise TimeoutError('got %d of %d bytes' % (len(buf), n))
    return bytes(buf)


def expect(ser, hdr):
    got = read_exact(ser, 3)
    if got != hdr:
        ser.reset_input_buffer()
        raise IOError('bad header %r (expected %r)' % (got, hdr))


def get_frame(ser):
    ser.reset_input_buffer()
    ser.write(b'F')
    expect(ser, b'FRM')
    raw = np.frombuffer(read_exact(ser, FRAME_W * FRAME_H * 2), np.uint8)
    return raw.reshape(FRAME_H, FRAME_W, 2)


def get_boxes(ser):
    ser.reset_input_buffer()
    ser.write(b'B')
    expect(ser, b'BOX')
    n = read_exact(ser, 1)[0]
    raw = read_exact(ser, 8 * 9)
    boxes = []
    for i in range(8):
        b = raw[i * 9:(i + 1) * 9]
        if b[0] & 1:
            w = lambda k: (b[k] << 8) | b[k + 1]
            boxes.append((w(1), w(3), w(5), w(7)))      # VGA coordinates
    return n, boxes


def get_status(ser):
    ser.reset_input_buffer()
    ser.write(b'S')
    expect(ser, b'STA')
    b = read_exact(ser, 5)
    cyc = int.from_bytes(b[:4], 'big')
    st = b[4]
    return dict(inference_ms=cyc / 1e5, camera_ok=bool(st & 0x80), fifo_overflow=bool(st & 0x40),
                picture_mode=bool(st & 0x20), nn_busy=bool(st & 0x10))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--port', required=True)
    ap.add_argument('--baud', type=int, default=921600)
    ap.add_argument('--save', help='directory to save frames as PNG')
    ap.add_argument('--once', help='grab one frame, save to this file, exit')
    ap.add_argument('--boxes', action='store_true', help='print boxes only')
    ap.add_argument('--no-model', action='store_true', help="don't run the Python model")
    args = ap.parse_args()

    ser = serial.Serial(args.port, args.baud, timeout=0.5)
    print(get_status(ser))
    if args.boxes:
        while True:
            print(get_boxes(ser))
            time.sleep(0.2)

    import cv2
    from yunet_model import frame565_to_bgr
    model = None
    if not args.no_model:
        model = load_model()
    if args.save:
        os.makedirs(args.save, exist_ok=True)
    k = 0
    while True:
        f565 = get_frame(ser)
        n, boxes = get_boxes(ser)
        bgr = frame565_to_bgr(f565)
        im = cv2.resize(bgr, (640, 480), interpolation=cv2.INTER_NEAREST)
        for x1, y1, x2, y2 in boxes:
            cv2.rectangle(im, (x1, y1), (x2, y2), (0, 255, 0), 2)
        if model is not None:
            for s in model(f565):
                x1, y1, x2, y2 = [v * 5 for v in s[:4]]
                cv2.rectangle(im, (x1, y1), (x2, y2), (255, 0, 255), 1)
        cv2.putText(im, 'FPGA (green): %d  model (magenta)' % n, (8, 20),
                    cv2.FONT_HERSHEY_SIMPLEX, 0.5, (255, 255, 255), 1)
        if args.save:
            cv2.imwrite(os.path.join(args.save, 'frame_%04d.png' % k), bgr)
        if args.once:
            cv2.imwrite(args.once, im)
            print('saved', args.once, boxes)
            return
        cv2.imshow('FPGA face detection', im)
        if cv2.waitKey(1) & 0xFF in (27, ord('q')):
            break
        k += 1


def load_model():
    """Bit-exact integer model, quantized the same way export_vhdl.py does."""
    import glob
    import cv2
    from yunet_model import (parse_onnx, calibrate, quantize, build_post_luts, run_int,
                             postprocess_int, load_nn_input)
    from export_vhdl import calib_inputs
    ops, heads, gi = parse_onnx(os.path.join(HERE, 'model', 'yunet_n_320_320.onnx'))
    paths = sorted(glob.glob(os.path.join(HERE, 'test_images', '*')))
    qops, info = quantize(ops, heads, gi, calibrate(ops, gi, calib_inputs(paths)))
    luts = build_post_luts(info, heads)
    print('note: model boxes match the FPGA only if export_vhdl.py used the same calibration set')
    return lambda f565: [s for s in postprocess_int(run_int(qops, gi, load_nn_input(f565)), heads, luts) if s]


if __name__ == '__main__':
    main()
