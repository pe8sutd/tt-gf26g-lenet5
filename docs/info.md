## How it works

You write a digit on a UART writing pad, a small convolutional network in the chip recognises it, and the 7-segment display shows it. The network follows LeNet-5, cut down until it fits in one tile:

| LeNet-5 | This chip |
|---|---|
| Input 32x32, grey | 14x14, 1 bit |
| C1 5x5 conv + S2 subsampling | one 4x4 conv with stride 2, 12 maps of 6x6, 1-bit output |
| C3 5x5 conv, partly connected | 3x3 conv, 24 maps of 4x4 in four separate groups, 2-bit output (clipped ReLU) |
| S4 average pooling | 2x2 sum pooling |
| C5 + F6 + OUT | one fully connected layer, 96 inputs to 10 scores, then argmax |
| about 60,000 real weights | 1,800 weights of -1, 0 or +1, stored as logic |

It recognises 92.7 % of the 10,000 MNIST test images (integer model; the RTL gave the same answer as the model on every image it was compared with).

**No image memory.** The chip never stores the picture. It only keeps the last 46 pixels, which is the 4x4 window of C1 and its line buffer, and the last 15 results of three C1 maps, which is the 3x3 window of C3 and its line buffer. The pad sends the picture 40 times, once for each of the 10 classes and 4 groups. In each pass one group adds its part to the score of one class. At 9600 baud this takes 1.2 s.

**One neuron.** All convolutions share one neuron. It counts in how many of nine places the input matches the weight, starting from minus its threshold. C1 takes 2 clocks per map, C3 takes 3 clocks per map plus one to add its output to the class score. Each pixel is finished before the next bit arrives.

### Serial protocol

8 data bits, no parity, 1 stop bit, LSB first. With a 10 MHz clock the chip runs at 9600 baud, or at 115200 baud when `ui[2]` is 1. One picture is 40 passes of 29 bytes, for class 0 to 9 and, inside each class, group 0 to 3:

| Byte | bit 0 | bits 1-7 |
|---|---|---|
| Header | 1 | bits 2:1 = group, bits 6:3 = class, bit 7 = 0 |
| 28 pixel bytes | 0 | seven pixels from left to right, 1 = ink, two bytes per row, top row first |

Every header restarts the pass, so an interrupted transfer does no harm. After the last pass the chip answers with the digit as one ASCII character.

### Pins

The UART pins follow the Tiny Tapeout pinout recommendations.

| Pin | Use |
|---|---|
| `uio[0]` | CTS, input, active low. Only used when `ui[5]` is 1. |
| `uio[1]` | TXD, always |
| `uio[2]` | RXD, when `ui[0]` is 1 |
| `uio[3]` | RTS, output, active low: low whenever the chip is out of reset |
| `ui[3]` / `uo[4]` | UART to USB through the demo board's RP2040, pair 1: RX / TX |
| `ui[1]` / `uo[0]` | UART to USB, pair 2: RX / TX, when `ui[4]` is 1 |
| `ui[0]` | 1 = RXD from the UART Pmod (`uio[2]`) |
| `ui[2]` | 0 = 9600 baud, 1 = 115200 baud (10 MHz clock) |
| `ui[4]` | USB pair: 0 = `ui[3]`/`uo[4]`, 1 = `ui[1]`/`uo[0]` |
| `ui[5]` | 1 = hardware flow control: the answer waits until CTS is low |
| `uo[6:0]`, `uo[7]` | 7-segment display, decimal point |
| `uio[7:4]` | the digit in binary, 15 until a digit is recognised |

The answer is always sent on `uio[1]`, `uo[4]` and `uo[0]` at once. The RP2040 can only read `uo[4]` or `uo[0]` as UART input, and both pins also drive the display (segments E and A). So they show their segments, except for the 1.2 ms in which the answer is sent; the flicker is too short to see. Between answers the RP2040 sees the segments on its RX line, and the bridge script ignores everything there that is not a digit character. `ui[3]` and `ui[1]` are inputs and do not touch the display. The UART Pmod row (`uio[3:0]`) has no such sharing.

The display is blank while a picture comes in. The decimal point changes with every result, so you can see that the same digit was recognised again.

## How to test

### With the demo board only (USB)

1. Plug the demo board into the computer by USB. Turn all DIP switches off, so they do not fight the RP2040 on the `ui` pins.
2. Open `pad/index.html` from the project repository in Chrome or Edge. Leave **Link** on "Demo board USB", press **Connect chip** and choose the board's serial port.
3. The page stops the board's MicroPython prompt and pastes `pad/tt_bridge.py` into it. The bridge selects this project, sets a 10 MHz clock, resets it, and connects the chip's UART (9600 baud) to the USB port.
4. Write a digit. After about 1.2 s the chip's answer appears on the page and on the board's display, next to the scores of the page's own copy of the network.

Without a browser: `python3 pad/send_digit.py board /dev/ttyACM0 7` sends a stored picture of a 7 (`COM3` or similar on Windows).

### With a USB-UART adapter

Plug a UART Pmod (such as a USB-UART Pmod) into the upper row of the bidirectional Pmod, or wire a 3.3 V adapter: adapter TX to `uio[2]`, adapter RX to `uio[1]`, GND to GND, and optionally adapter RTS to `uio[0]` (CTS) and adapter CTS to `uio[3]` (RTS). Set `ui[0]` to 1, `ui[2]` to 0 for 9600 or 1 for 115200 baud, and `ui[5]` to 1 if CTS is connected. Set the project clock to 10 MHz. On the pad page choose **Link** "USB-UART adapter" and the same baud rate, or run `python3 pad/send_digit.py adapter /dev/ttyUSB0 7`.

## External hardware

- The Tiny Tapeout demo board (its RP2040 is the USB link, its 7-segment display shows the result)
- Computer with Chrome or Edge as the writing pad
- Optional: a 3.3 V USB-UART adapter
