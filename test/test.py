# SPDX-FileCopyrightText: © 2026 pe8sutd
# SPDX-License-Identifier: Apache-2.0
"""Sends images over the UART exactly as the writing pad does and checks the
7-segment display, the digit pins and the UART answer against the integer
reference model in model/golden.py."""
import os
import random
import sys

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, with_timeout

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "model"))
from golden import Golden, frame  # noqa: E402

from digits import DIGITS  # noqa: E402

FAST, SLOW = 87, 1042  # clock cycles per UART bit at 10 MHz: 115200 and 9600 baud
SEG = [0x3F, 0x06, 0x5B, 0x4F, 0x66, 0x6D, 0x7D, 0x07, 0x7F, 0x6F]
GL = os.environ.get("GATES") == "yes"
golden = Golden()


def pin(dut, i):
    """One uio output."""
    return int(dut.uio_out.value[i])


def to_bits(img):
    return [[int(c == "#") for c in row] for row in img]


class Pad:
    """UART host: the demo board's RP2040 (RX ui[3], TX uo[4]) or a PMOD (uio[2], uio[1])."""

    def __init__(self, dut, pmod=False, slow=False):
        self.dut, self.pmod, self.bit = dut, pmod, SLOW if slow else FAST
        self.fast = 0 if slow else 4  # ui[2]

    def drive(self, v):
        if self.pmod:
            self.dut.ui_in.value = 1 | self.fast
            self.dut.uio_in.value = v << 2
        else:
            self.dut.ui_in.value = v << 3 | self.fast

    async def send(self, data):
        for byte in data:
            for bit in [0] + [byte >> i & 1 for i in range(8)] + [1]:
                self.drive(bit)
                await ClockCycles(self.dut.clk, self.bit)

    async def receive(self):
        """One character, read where the RP2040 reads it (uo[4]); uio[1] must agree."""
        dut, bit = self.dut, self.bit
        txd = lambda: int(dut.uo_out.value[4])  # noqa: E731
        both = lambda: (txd(), pin(dut, 1))  # noqa: E731
        # uo[4] is a display segment until the answer; uio[1] idles high: wait for its start bit
        while pin(dut, 1):
            await ClockCycles(dut.clk, 2)
        await ClockCycles(dut.clk, bit // 2)
        assert both() == (0, 0), "start bit"
        ch = 0
        for i in range(8):
            await ClockCycles(dut.clk, bit)
            b = txd()
            assert pin(dut, 1) == b, "uio[1] and uo[4] carry the same TXD"
            ch |= b << i
        await ClockCycles(dut.clk, bit)
        assert both() == (1, 1), "stop bit"
        return ch


async def start(dut, pmod=False, slow=False):
    cocotb.start_soon(Clock(dut.clk, 100, unit="ns").start())
    pad = Pad(dut, pmod, slow)
    dut.ena.value = 1
    dut.uio_in.value = 0
    pad.drive(1)
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 60)  # long enough to flush the shift registers
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 10)
    assert dut.uio_oe.value == 0xF3
    assert dut.uo_out.value == 0, "display must be blank after reset"
    assert pin(dut, 1) == 1 and pin(dut, 0) == 0, "TXD idles high, VALID is low"
    return pad


async def recognise(dut, pad, img, name):
    """Send one image and check everything the chip shows."""
    expect = golden.classify(img)
    dp = int(dut.uo_out.value) >> 7
    answer = cocotb.start_soon(pad.receive())
    await pad.send(frame(img))
    ch = await with_timeout(answer, 4 * pad.bit, "us")
    await ClockCycles(dut.clk, pad.bit)  # stop bit over: uo[4] is segment E again
    out, uio = int(dut.uo_out.value), int(dut.uio_out.value)
    dut._log.info(f"{name}: chip says {chr(ch)}, model says {expect}")
    assert ch == ord("0") + expect
    assert uio >> 4 == expect and uio & 1 == 1
    assert out & 0x7F == SEG[expect]
    assert out >> 7 == 1 - dp, "decimal point flips on every result"
    return expect


@cocotb.test()
async def test_digits(dut):
    """Handwritten digits are recognised (also at gate level)."""
    pad = await start(dut)
    for d in range(10):
        assert await recognise(dut, pad, to_bits(DIGITS[d]), f"digit {d}") == d


@cocotb.test(skip=GL)
async def test_noise(dut):
    """Random images give the same class as the reference model."""
    rnd = random.Random(1)
    pad = await start(dut)
    for i in range(4):
        p = rnd.random()
        img = [[int(rnd.random() < p) for _ in range(14)] for _ in range(14)]
        await recognise(dut, pad, img, f"noise {i}")


@cocotb.test(skip=GL)
async def test_resync_and_pmod(dut):
    """An aborted image does not disturb the next one; RX on uio[2] works."""
    pad = await start(dut, pmod=True)
    await pad.send(frame(to_bits(DIGITS[8]))[:300])
    assert pin(dut, 0) == 0
    await recognise(dut, pad, to_bits(DIGITS[5]), "after abort")


@cocotb.test(skip=GL)
async def test_glitch(dut):
    """A short low pulse on RX is not taken for a start bit."""
    pad = await start(dut)
    for _ in range(3):
        pad.drive(0)
        await ClockCycles(dut.clk, pad.bit // 4)
        pad.drive(1)
        await ClockCycles(dut.clk, pad.bit // 3)
    await ClockCycles(dut.clk, pad.bit)
    await recognise(dut, pad, to_bits(DIGITS[2]), "after glitches")


@cocotb.test(skip=GL)
async def test_9600_baud(dut):
    """The default 9600 baud (ui[2] = 0) through the demo board pins."""
    pad = await start(dut, slow=True)
    await recognise(dut, pad, to_bits(DIGITS[4]), "9600 baud")
