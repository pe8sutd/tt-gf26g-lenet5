#!/usr/bin/env python3
"""Send one digit to the chip from the command line (needs: pip install pyserial).

  python3 pad/send_digit.py /dev/ttyUSB0 7              digit from test/digits.py
  python3 pad/send_digit.py /dev/ttyUSB0 drawing.txt    14 lines of 14 characters, # = ink
"""
import os, sys
import serial
here = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [os.path.join(here, "..", "model"), os.path.join(here, "..", "test")]
from digits import DIGITS
from golden import Golden, frame

port, what = sys.argv[1], sys.argv[2]
baud = int(sys.argv[3]) if len(sys.argv) > 3 else 230400       # chip clock / 64
rows = DIGITS[int(what)] if what.isdigit() else open(what).read().splitlines()[:14]
img = [[int(c == "#") for c in r.ljust(14)[:14]] for r in rows]
with serial.Serial(port, baud, timeout=2) as s:
    s.reset_input_buffer(); s.write(frame(img))
    print("chip:", s.read(1).decode() or "no answer", " model:", Golden().classify(img))
