![](../../workflows/gds/badge.svg) ![](../../workflows/docs/badge.svg) ![](../../workflows/test/badge.svg)

# Handwritten digit CNN with UART writing pad

A LeNet-5-style network in one Tiny Tapeout tile (GF180MCU, shuttle TTGF26g). Write a digit on the pad page, it travels over the demo board's USB link (9600 baud UART), and the chip shows the digit on the 7-segment display and sends it back to the page.

- [How it works, protocol and how to test](docs/info.md)
- [Writing pad](pad/index.html): open it in Chrome or Edge. It also runs without a chip.

| Folder | Contents |
|---|---|
| `src/` | `project.v` pins and protocol, `lenet.v` network, `uart_rx_tx.v`, `seg7.v`, `clk_gate.v`, `weights.v` (generated) |
| `test/` | cocotb test bench, compares the chip with the integer reference model |
| `model/` | `train.py` training, `weights.json` result, `golden.py` reference model, `gen_rom.py` and `gen_pad.py` generators |
| `pad/` | writing pad page, `tt_bridge.py` for the demo board's RP2040, command line sender |

## Rebuild the weights

```
python3 model/train.py --data mnist --epochs 60 --aug 0.4 --seed 11 --out model/weights.json   # needs PyTorch and the MNIST files
python3 model/gen_rom.py && python3 model/gen_pad.py && python3 model/make_test_digits.py mnist
cd test && make
```

| Data (integer model) | Accuracy |
|---|---|
| MNIST test set, 10,000 images | 92.7 % |
| Validation images, randomly rotated, scaled and shifted | 91.9 % |

The test digits in `test/digits.py` come from the [MNIST](http://yann.lecun.com/exdb/mnist/) test set.
