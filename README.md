# hwdb

Hardware descriptions of the phones and their chips, and the generators that turn them into code and catalogs:

- `lib/data/*.cfg`: SoCs (modules, interrupts, DMA, pins, monitor signals, QEMU integration, DSP).
- `lib/data/modules/`, `lib/data/dsp/`: on-chip module and DSP peripheral registers.
- `lib/data/peripheral/`: registers of external chips.
- `lib/data/pinout/`, `lib/data/cfi/`: packages and flash CFI dumps.
- `lib/data/board/`: boards for the emulator and the BSP.
- `lib/data/hw/`: chip and board catalog from the schematics, see its [README](lib/data/hw/README.md).

The generators write into the sibling `bsp` and `qemu` checkouts of [pmb887x-emu](https://github.com/siemens-mobile-hacks/pmb887x-emu), which commit the generated files:

```sh
tools/gen_headers.pl        # bsp/lib/gen
tools/qemu.sh               # qemu register headers, decoders, SoC and flash tables
```
