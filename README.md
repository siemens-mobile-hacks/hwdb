# hwdb

Hardware descriptions of Siemens-era phones and their chips, and the generators that turn them into BSP headers, QEMU tables and public catalogs.

## Layout

| Path | Contents |
|---|---|
| `soc/<family>/<chip>.cfg` | SoC: module instances, interrupts, DMA, GPIO functions, monitor signals, QEMU wiring |
| `ip/<vendor>/<MODULE>.cfg` | Registers of on-chip modules: `amba`, `ti`, `qcom` |
| `ip/ifx/16/`, `ip/ifx/32/` | Registers of the Infineon modules by register width |
| `ip/ifx-dsp/` | Registers of the Infineon DSP peripherals |
| `ip/ati-xtensa/` | Registers of the ATI Imageon media DSP blocks (per-core control, mailbox, memory bridge, semaphores, debug) |
| `dsp/<family>/<hardware version>.cfg` | DSP memory map, peripheral placement and wiring |
| `chip/<class>/<CHIP>.cfg` | Registers of external chips |
| `chip/flash/cfi/` | Flash CFI dumps |
| `chip/flash/nand/` | NAND flash chips: ID, geometry, delays and supply limits |
| `chip/sdmmc/` | SD and MMC cards: registers and delays |
| `board/` | Boards for the emulator and the BSP |
| `hw/` | Chip and board catalog from the schematics, see [hw/README.md](hw/README.md) |
| `hw/pinout/` | SoC packages |

## SoC table

Each module instance is a row `name addr type id clock bus irqs`.

| Column | Value |
|---|---|
| `type`, `id` | `IFX` with the ID of an Infineon module, `AMBA` with the PrimeCell peripheral ID, or `IP` with the path of a module that reports no ID or whose ID is not known (`IP ti/UART`) |
| `clock` | Output of the SoC clock module (CGU on the PMB887x, CLKM on the OMAP310) that clocks the module, `-` for none |
| `bus` | Bus whose timing applies to the module in QEMU, `-` for none |
| `irqs` | Interrupt lines in the order of the module's `.irq` declarations: a number, or `<controller>:<line>` |

## Width, core and interrupt directives

| Directive | File | Meaning |
|---|---|---|
| `.width 8\|16\|32` | SoC | Bus width of the SoC, the default for `.width` and `.access` of its modules |
| `.cpu <model>` | SoC | Core model of QEMU for the C166 chips |
| `.irq_controller <name> <first>` | SoC | Interrupt controller whose line `n` has the number `first + n` |
| `.constant <module> <register> <value>` | SoC | Register with a fixed value, for the C166 chips |
| `.property <module> <property> <value>` | SoC, DSP | Property of the QEMU model of a module, for the PMB887x and C166 chips and the DSP |
| `.qemu <module> <model>` | SoC | QEMU model of a module instead of the one in its description, `-` for none |
| `.xbus_window <window> <address> <size>` | SoC | Data addresses of the modules behind an X-Bus window |
| `.xbus_ram <address> <module>` | SoC | RAM of a module behind an X-Bus window, at an address of its `.xbus_window` |
| `.multi <vendor>/<MODULE>` | SoC | Register macros that take the base, for a module with one instance. Modules with several instances always get them. |
| `.width 8\|16\|32` | module | Register width. For `IFX` modules it must match the ID: class `0xC0` is 32-bit, the others 16-bit. |
| `.access 8\|16\|32` | module | Access width of the generated macros, needed where the SoC width does not fit, as for registers packed by 2 bytes |

## Register placement

A module description knows no SoC and no addresses: the registers have offsets inside the module, and all instances and all chips with this module share one description.

On the C166 chips the registers of one module are scattered over the SFR and ESFR areas, and other chips have them at other addresses.
Such a module gets the base `-`, and the SoC places every register itself.

`.register <module> <register> <address>` in the SoC file places one register; the address `-` removes it.
A module with 16-bit access reaches a 32-bit register as two halves, and the SoC places them as `<register>_LO` and `<register>_HI`.
An element of an indexed register is named with its index (`CC7`), and the name without an index (`CC`) places all elements one after another.

## Boot ROM

`.brom <address> [<image>]` in the SoC file gives the address of the boot ROM after a reset and the path of its dump, relative to the root of `hwdb`.
The generator embeds the image into the QEMU tables of the C166 chips.

## Generators

| Command | Output |
|---|---|
| `tools/bsp.sh` | `bsp/lib/gen`, `omap-bsp/include/gen`, `egold-bsp/lib/gen` and `msm-bsp/include/gen` of [pmb887x-emu](https://github.com/siemens-mobile-hacks/pmb887x-emu) |
| `tools/qemu.sh` | Register headers, decoders, SoC and flash tables in `qemu` of pmb887x-emu |
| `tools/gen_headers.pl <family> <dir>` | Headers of one SoC family, for example `omap` in [omap310-dev](https://github.com/siemens-mobile-hacks/omap310-dev), `c166` in [egold-dev](https://github.com/siemens-mobile-hacks/egold-dev) or `msm` in [msm-dev](https://github.com/siemens-mobile-hacks/msm-dev) |

`bsp.sh` and `qemu.sh` expect `hwdb`, `bsp`, `omap-bsp`, `egold-bsp`, `msm-bsp` and `qemu` side by side, as the submodules of pmb887x-emu are.

`tools/gen_soc_qemu.pl QEMU_ROOT` writes the QEMU tables with one generator per `soc/<family>` (`tools/lib/Sie/QemuSoc/Pmb887x.pm`, `Omap.pm`, `C166.pm`, `Msm.pm`) and per `dsp/<family>` (`tools/lib/Sie/QemuDsp/IfxTeak.pm`), on the shared helpers in `tools/lib/Sie/QemuSoc.pm`.
A family gets QEMU tables once its generator is listed in `%SOC_GENERATORS` or `%DSP_GENERATORS` of `gen_soc_qemu.pl`; `dsp/ati-xtensa` has none yet.

CI publishes Ghidra and IDA symbols for every SoC and every board, and the JSON catalogs, at <https://siepatch.dev/hwdb/>.
SoC symbols name the GPIO pins after the SoC; board symbols add the board aliases.
`index.json` lists the symbol files; board entries carry a `board` field.
