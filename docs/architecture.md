# Architecture

How the Osmium kernel is built, how it boots on each architecture, and what
it doesn't do yet. For setup and commands, see
[development.md](development.md).

## Layout

| Path | Holds |
| --- | --- |
| `Kernel/Core/` | Portable Swift every kernel shares: the console, number formatting, `panic`, the memory map, and the readers for the device tree and PVH's `start_info` |
| `Kernel/Arch/<arch>/` | One architecture: `Boot.S`, `linker.ld`, `arch.mk`, `Platform.swift`, `Exceptions.swift` |
| `Kernel/Main/` | `kmain` for the real kernel |
| `Kernel/Testing/` | The test harness, with `kmain` for test kernels, and fixtures such as QEMU's device tree |
| `Kernel/Tests/<Suite>/` | One test suite each |
| `Kernel/Runtime/` | `memset`, `memcpy`, `memmove`, and `memcmp`, which compiled code calls |
| `Kernel/Bridge.h` | Everything C and assembly give to Swift |
| `Sources/`, `Tests/` | `osmium-test` and its tests, built with SwiftPM |

The kernel is one Swift module, `Kernel`, compiled from `Core`, one `Arch`
folder, and either `Main` or `Testing` plus a suite. Shared code calls
`Platform.write(_:)`, `Platform.powerOff()`, and the rest as ordinary
static functions: each architecture's `Platform.swift` defines the same
`enum Platform`, and the build picks one. There's no protocol and no
runtime dispatch. [Kernel/Arch/README.md](../Kernel/Arch/README.md) lists
everything an architecture provides.

## Build

The Makefile drives the swift.org toolchain's `swiftc`, `clang`, and
`ld.lld` directly, because SwiftPM can't take a linker script or a
bare-metal target. Swift compiles in one pass (`-wmo`) to one object, and
`ld.lld` links it with the boot code and the C runtime using the
architecture's linker script.

Some flags matter more than they look:

| Flag | Why |
| --- | --- |
| `-enable-experimental-feature Embedded` | Embedded Swift: no runtime metadata, no reflection, no heap unless asked for |
| `-Xfrontend -function-sections`, `--gc-sections` | The linker drops code nothing calls, including the Swift runtime's allocator calls, so the kernel needs no heap |
| `-Xcc -ffreestanding` | Keeps the C importer from reading the host's headers, such as the macOS SDK's or glibc's `stdint.h` |
| `-Xfrontend -disable-stack-protector` | There's no stack protector runtime to call |
| `-Xcc -mstrict-align` (aarch64) | The MMU is off, so all memory is Device memory, where an unaligned access faults |
| `-Xcc -mno-red-zone` (x86_64) | An exception pushes onto the current stack, over the 128 bytes below the stack pointer that the ABI otherwise lets code use |
| `-Osize -g` | Small code, with debug info for lldb and `llvm-symbolizer` |
| `-D KERNEL_TESTS` | Test kernels only: a panic stops QEMU instead of halting |

## Boot on aarch64

QEMU boots the kernel as a Linux arm64 `Image`, the boot protocol in
Linux's `Documentation/arch/arm64/booting.rst`. The Makefile copies
`osmium.elf` to a flat `osmium.bin` with `llvm-objcopy`, and the first 64
bytes of `Boot.S` are the Image header: a branch over the header, the load
offset (512 KiB), the size including `.bss` and the stacks, and the magic
`ARM\x64`. An ELF kernel gets no device tree from QEMU, which is why the
kernel boots this way.

QEMU loads the Image at the start of RAM, `0x40000000`, plus the load
offset, which is the kernel's link address, `0x40080000`. It writes its
device tree further up, at the start of RAM plus half the RAM or 128 MiB,
whichever is less (`0x44000000` with `-m 128M`). A four-instruction loader
at `0x40000000` puts the device tree's address in `x0`, zeroes `x1` to
`x3`, and jumps to the kernel at EL1 with the MMU and caches off.

1. `Boot.S` keeps `x0` for `kmain`.
2. Cores other than the first (by `MPIDR_EL1.Aff0`) wait in `wfe` for good.
   On `virt`, they start powered off anyway.
3. The kernel isn't position independent, so it compares where it's running
   (`adr`) with its link address. If they differ, it writes a panic message
   to the UART from assembly and stops.
4. FP and SIMD are allowed at EL1 (`CPACR_EL1.FPEN`), since both compilers
   use SIMD registers for copies.
5. The stack pointer is set, `VBAR_EL1` points at the exception vectors,
   and `.bss` is zeroed.
6. `kmain` runs with the device tree's address. It prints the banner, then
   `Platform.start(bootArgument:)` panics unless the CPU is at EL1, which
   it isn't if QEMU emulates EL2 (`virtualization=on`), and reads the
   device tree.

The device tree reader in `Kernel/Core/DeviceTree.swift` checks the header,
accepts format version 17, and checks every offset and length before
reading it. From the tree it takes:

- **Memory**: every range in the `reg` of each `memory` node under the root,
  in the tree's order. With NUMA, QEMU gives one node per NUMA node.
- **The console**: the node `/chosen`'s `stdout-path` names, which must be
  a full path to a child of the root and compatible with `arm,pl011`.
  Output moves to that UART's address once it's read. Until then, it uses
  `0x09000000`, where `virt` puts it, so an earlier panic is still seen.

Anything it can't read, or can't read safely, such as an alias in
`stdout-path` or a newer incompatible format, stops the kernel with
`KERNEL PANIC: Can't read the device tree.` and a line saying why.

Power-off is the PSCI `SYSTEM_OFF` call through `hvc`, which is how `virt`
takes PSCI calls when it doesn't emulate EL2 or EL3.

## Boot on x86_64

QEMU's `q35` machine loads the kernel through PVH: it reads the 32-bit entry
point from a Xen ELF note and jumps there in 32-bit protected mode, with
paging off and no stack. SeaBIOS runs first; with `-display none`, as
`make run` uses, it writes nothing to the serial port.

1. `_start` keeps `ebx`, which holds the address of PVH's `start_info`
   structure, and checks with CPUID that the CPU has long mode. If not, it writes
   a panic message to COM1 from assembly and halts, since Swift can't run.
2. `.bss` is zeroed, and the first 1 GiB is mapped one to one with 2 MiB
   pages: one PML4 entry, one PDPT entry, and 512 page directory entries.
3. `CR4` turns on PAE and SSE, `CR3` gets the page tables, `EFER.LME`
   allows long mode, and `CR0.PG` turns on paging, which enters it.
4. A 64-bit GDT is loaded, and a far jump starts 64-bit code.
5. The IDT's 32 exception entries are filled in, and `kmain` runs with
   `start_info`'s address. After the banner,
   `Platform.start(bootArgument:)` reads the memory map from it.

QEMU's PVH loader writes `start_info` (version 1) and its memory map in low
memory, at `0x1580` and `0x15c8` with QEMU 11.1. The reader in
`Kernel/Core/StartInfo.swift` checks the magic number, needs version 1 or
newer for the memory map, and checks that `start_info` and the whole map lie
in the first 1 GiB, the only memory mapped, before reading either. It keeps
the entries of type 1, usable RAM, in the order given:

```
Memory 0x0000000000000000 to 0x000000000009fc00 (639 KiB)
Memory 0x0000000000100000 to 0x0000000007fdf000 (129916 KiB)
```

With more than about 2 GiB, `q35` puts the rest above 4 GiB, as a third
range. Anything the reader can't read stops the kernel with
`KERNEL PANIC: Can't read PVH's start_info.` and a line saying why.

Output goes to COM1 (port `0x3F8`). Power-off writes ACPI sleep state S5 to
the PM1a control register at port `0x604`. That address and value are what
QEMU's `q35` machine with SeaBIOS uses; other machines need them read from
the ACPI tables. QEMU powers off a moment after the write, so the kernel
halts while it waits.

## Memory layout

| | aarch64 | x86_64 |
| --- | --- | --- |
| Kernel loads at | `0x40080000` | `0x100000` (1 MiB) |
| Boot loader's data | Device tree at `0x44000000` with 128 MiB of RAM | `start_info` at `0x1580`, its memory map at `0x15c8` |
| Stack | 64 KiB, after `.bss` | 64 KiB, after `.bss` |
| Exception stack | 16 KiB, after the stack | 16 KiB, after the stack |
| Page tables | None; the MMU is off | 12 KiB in `.bss`, mapping 1 GiB |
| Image size, with stacks | 97 KiB | 101 KiB |

## Exceptions and panics

`panic(_:details:)` writes `KERNEL PANIC: <message>`, any detail lines,
and halts. Each architecture sends every CPU exception to `arch_exception`
in its `Exceptions.swift`, on the exception stack, which describes the
exception and panics with its address:

- **aarch64**: a 16-entry vector table. The exception class in `ESR_EL1`
  says what happened; `brk #1` is a Swift runtime trap. Aborts also show
  `FAR_EL1`.
- **x86_64**: one stub for each of the 32 exception vectors, which pushes
  an error code of 0 where the CPU doesn't push one. `ud2` inside the
  kernel image is a Swift runtime trap. Page faults also show `CR2`.

A panic that starts while another is being written halts without writing,
so a console that faults can't loop forever. In a test kernel, a panic
stops QEMU instead of halting.

[development.md](development.md#reading-a-panic) shows how to read one.

## Current limits

- **No heap.** No classes, `Array`, or `String` in the kernel.
- **No memory management.** aarch64 runs with the MMU off; x86_64 maps only
  the first 1 GiB, one to one. Nothing guards the end of a stack, so a
  stack overflow goes unnoticed.
- **No interrupts, timers, or second core.** Interrupts stay masked, and
  only the first core runs.
- **QEMU only.** The power-off methods, x86_64's COM1, and the load
  addresses are QEMU's `virt` and `q35` machines. Nothing has run on real
  hardware, and there's no ACPI parsing.
- **The memory map is RAM only.** Both readers keep usable RAM and drop
  the rest: reserved entries in PVH's map, and the device tree's
  reservation block and `/reserved-memory`. The RAM they report still holds
  the kernel, the device tree, and `start_info` with its map. Nothing hands
  out memory yet, so nothing uses those by mistake.
- **The device tree reader reads little.** It takes the memory and the
  console. The console must be a PL011 that's a child of the root, named by
  a full path.
- **x86_64 stack faults.** The CPU pushes an exception frame on the current
  stack before the handler moves to the exception stack. If that stack is
  unusable, the result is a triple fault, which QEMU ends without a message,
  until the IDT uses IST stacks.
- **aarch64 PSCI** is called through `hvc`, which is right for `virt`
  without EL2 or EL3; other setups need `smc`.
