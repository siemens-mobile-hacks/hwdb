# hwdb

Hardware descriptions of the phones and their chips, and the generators that turn them into code and catalogs:

- `soc/<family>/<chip>.cfg`: SoCs (modules, interrupts, DMA, pins, monitor signals, QEMU integration, DSP).
- `ip/<vendor>/`: on-chip module registers by IP vendor (`ifx`, `amba`).
- `dsp/`: DSP peripheral registers.
- `chip/<class>/`: registers of external chips; `chip/flash/cfi/`: flash CFI dumps.
- `board/`: boards for the emulator and the BSP.
- `hw/`: chip and board catalog from the schematics, see its [README](hw/README.md); `hw/pinout/`: SoC packages.

The generators write into the sibling `bsp` and `qemu` checkouts of [pmb887x-emu](https://github.com/siemens-mobile-hacks/pmb887x-emu), which commit the generated files:

```sh
tools/gen_headers.pl        # bsp/lib/gen
tools/qemu.sh               # qemu register headers, decoders, SoC and flash tables
```
