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

| Pin | Use |
|---|---|
| `ui[3]` | RXD. On the demo board this is the RP2040's UART TX, which the USB bridge uses. |
| `uo[4]` | Segment E, and TXD while the answer is sent. On the demo board this is the RP2040's UART RX. |
| `uo[6:0]`, `uo[7]` | 7-segment display, decimal point |
| `ui[2]` | 0 = 9600 baud, 1 = 115200 baud (10 MHz clock) |
| `ui[0]` | 1 = take RXD from `uio[2]` instead of `ui[3]` (USB-UART adapter) |
| `uio[1]` | TXD, always, for an adapter |
| `uio[0]`, `uio[7:4]` | VALID and the digit in binary |

The demo board's RP2040 only reads `uo[4]` (or `uo[0]`) as its UART input, and both pins also drive the display. So `uo[4]` shows segment E, except for the 1.2 ms in which the answer is sent; the flicker is too short to see. Between answers the RP2040 sees segment E on its RX line. The bridge script ignores everything there that is not a digit character. `ui[3]` is an input and does not touch the display.

The display is blank while a picture comes in. The decimal point changes with every result, so you can see that the same digit was recognised again.

## How to test

### With the demo board only (USB)

1. Plug the demo board into the computer by USB. Turn DIP switches 1 to 4 off, so they do not fight the RP2040 on `ui[3]`, `ui[2]` and `ui[0]`.
2. Open `pad/index.html` from the project repository in Chrome or Edge. Leave **Link** on "Demo board USB", press **Connect chip** and choose the board's serial port.
3. The page stops the board's MicroPython prompt and pastes `pad/tt_bridge.py` into it. The bridge selects this project, sets a 10 MHz clock, resets it, and connects the chip's UART (9600 baud) to the USB port.
4. Write a digit. After about 1.2 s the chip's answer appears on the page and on the board's display, next to the scores of the page's own copy of the network.

Without a browser: `python3 pad/send_digit.py board /dev/ttyACM0 7` sends a stored picture of a 7 (`COM3` or similar on Windows).

### With a USB-UART adapter

Connect a 3.3 V adapter: adapter TX to `uio[2]`, adapter RX to `uio[1]`, GND to GND. Set `ui[0]` to 1, and `ui[2]` to 0 for 9600 or 1 for 115200 baud. Set the project clock to 10 MHz. On the pad page choose **Link** "USB-UART adapter" and the same baud rate, or run `python3 pad/send_digit.py adapter /dev/ttyUSB0 7`.

## External hardware

- The Tiny Tapeout demo board (its RP2040 is the USB link, its 7-segment display shows the result)
- Computer with Chrome or Edge as the writing pad
- Optional: a 3.3 V USB-UART adapter
