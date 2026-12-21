# hwdb

Hardware descriptions of the phones and their chips, and the generators that turn them into code and catalogs:

- `soc/<family>/<chip>.cfg`: SoCs (`pmb887x`, `omap`): module instances, interrupts, DMA, pins, monitor signals, QEMU integration, DSP.
- `ip/<vendor>/`: on-chip module registers by IP vendor (`ifx`, `amba`, `ti`); `ip/ifx-dsp/`: peripherals of the Infineon TeakLite DSP.
- `dsp/<family>/<hardware version>.cfg`: DSPs (memory map, peripheral placement); a SoC selects one with `.dsp_hardware_version`.
- `chip/<class>/`: registers of external chips; `chip/flash/cfi/`: flash CFI dumps.
- `board/`: boards for the emulator and the BSP.
- `hw/`: chip and board catalog from the schematics, see its [README](hw/README.md); `hw/pinout/`: SoC packages.

## SoC and module descriptions

A SoC table row is `name addr type id clock bus irqs`.
`type` and `id` select the module description: `IFX` (Infineon module ID) or `AMBA` (PrimeCell peripheral ID) with the hardware ID the module reports, or `IP` with the path of a description that has no such ID (`IP ti/UART`, `IP ifx/CGU`).
`irqs` lists the lines of the module's `.irq` declarations in order: a number, or `<controller>:<line>` for a SoC that declares `.irq_controller <name> <first number>`.

| Directive | In | Meaning |
|---|---|---|
| `.width 8\|16\|32` | SoC | bus width of the SoC; the default for `.width` and `.access` of its modules |
| `.multi <vendor>/<module>` | SoC | base-taking register macros for a module with one instance here; modules with several instances get them anyway |
| `.width 8\|16\|32` | module | width of the module registers; checked against the ID of `IFX` modules (class `0xC0` is 32-bit, others 16-bit) |
| `.access 8\|16\|32` | module | access width in the headers (`MMIO<access>`), when the SoC width cannot be used, as for registers packed by 2 bytes |

## Generators

They write into the sibling `bsp` and `qemu` checkouts of [pmb887x-emu](https://github.com/siemens-mobile-hacks/pmb887x-emu), which commit the generated files:

```sh
tools/bsp.sh                # bsp/lib/gen
tools/qemu.sh               # qemu register headers, decoders, SoC and flash tables
```

Headers for another SoC family go to the directory of its project:

```sh
tools/gen_headers.pl omap ../omap310-dev/include/gen
```

`tools/gen_symbols.pl gen_all DIR` writes Ghidra and IDA symbols for every board and for every SoC without a board.
