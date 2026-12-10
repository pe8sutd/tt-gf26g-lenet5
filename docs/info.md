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

**No image memory.** The chip never stores the picture. It only keeps the last 46 pixels, which is the 4x4 window of C1 and its line buffer, and the last 15 results of three C1 maps, which is the 3x3 window of C3 and its line buffer. The pad sends the picture 40 times, once for each of the 10 classes and 4 groups. In each pass one group adds its part to the score of one class. At 230400 baud this takes 50 ms.

**One neuron.** All convolutions share one neuron. It counts in how many of nine places the input matches the weight, starting from minus its threshold. C1 takes 2 clocks per map, C3 takes 3 clocks per map plus one to add its output to the class score. Each pixel is finished before the next bit arrives.

### Serial protocol

8 data bits, no parity, 1 stop bit, LSB first. The baud rate is always clock / 64, so 230400 baud at 14.7456 MHz. One picture is 40 passes of 29 bytes, for class 0 to 9 and, inside each class, group 0 to 3:

| Byte | bit 0 | bits 1-7 |
|---|---|---|
| Header | 1 | bits 2:1 = group, bits 6:3 = class, bit 7 = 0 |
| 28 pixel bytes | 0 | seven pixels from left to right, 1 = ink, two bytes per row, top row first |

Every header restarts the pass, so an interrupted transfer does no harm. After the last pass the chip answers with the digit as one ASCII character on TXD.

### Pins

- `ui[3]` is RXD, or `uio[2]` when `ui[0]` is 1. `uio[1]` is TXD.
- `uo[6:0]` drive the display. It is blank until a digit is recognised and while a picture comes in. The decimal point changes with every result, so you can see that the same digit was recognised again.
- `uio[0]` is VALID and `uio[7:4]` is the digit in binary.

## How to test

1. Select the design, set the clock to 14.7456 MHz and reset it (at least 60 clock cycles).
2. Connect a 3.3 V USB-UART adapter: adapter TX to `uio[2]`, adapter RX to `uio[1]`, and GND. Set `ui[0]` to 1. To use `ui[3]` as input instead, leave `ui[0]` at 0.
3. Open `pad/index.html` from the project repository in Chrome or Edge, press **Connect chip**, choose the adapter and write a digit. The page centres and scales the drawing like MNIST, sends it, and shows the chip's answer next to the scores of its own copy of the network.

Without a browser, `python3 pad/send_digit.py /dev/ttyUSB0 7` sends a stored picture of a 7.

For another clock frequency, set the baud rate to clock / 64 on the pad page.

## External hardware

- 3.3 V USB-UART adapter that supports 230400 baud
- Computer with Chrome or Edge as the writing pad
- The 7-segment display on the Tiny Tapeout demo board
