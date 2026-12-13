# Architecture

How the Osmium kernel is built, how it boots on each architecture, and what
it doesn't do yet. For setup and commands, see
[development.md](development.md).

## Layout

| Path | Holds |
| --- | --- |
| `Kernel/Core/` | Portable Swift every kernel shares: the console, number formatting, `panic`, the memory map, the readers for the device tree, PVH's `start_info`, and ACPI's MADT, the cores, spin locks, the page allocator, the heap, the tick count, threads, and the bounded queue |
| `Kernel/Arch/<arch>/` | One architecture: `Boot.S`, `linker.ld`, `arch.mk`, `Platform.swift`, `Exceptions.swift` |
| `Kernel/Shell/` | The shell: the `Terminal` protocol, the shell itself, and its commands |
| `Kernel/Main/` | `kmain` for the real kernel, which ends by starting the shell |
| `Kernel/Testing/` | The test harness, with `kmain` for test kernels, and fixtures such as QEMU's device tree |
| `Kernel/Tests/<Suite>/` | One test suite each |
| `Kernel/Runtime/` | `memset`, `memcpy`, `memmove`, `memcmp`, `arc4random_buf`, and `ceil`, which compiled code calls, and storage assembly needs at a fixed address: `thread_stack_pointers`, for the thread switch, and `core_numbers`, for x86_64's GS base |
| `Kernel/Bridge.h` | Everything C and assembly give to Swift |
| `Sources/`, `Tests/` | `osmium-test` and its tests, built with SwiftPM |

The kernel is one Swift module, `Kernel`, compiled from `Core`, one `Arch`
folder, `Shell`, and either `Main` or `Testing` plus a suite. Shared code calls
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
| `-enable-experimental-feature Embedded` | Embedded Swift: no runtime metadata or reflection, and allocation through `posix_memalign` and `free` |
| `-Xfrontend -function-sections`, `--gc-sections` | The linker drops code nothing calls, including the Unicode tables a kernel doesn't use |
| `-Xcc -ffreestanding` | Keeps the C importer from reading the host's headers, such as the macOS SDK's or glibc's `stdint.h` |
| `-Xfrontend -disable-stack-protector` | There's no stack protector runtime to call |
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
2. Cores other than the first (by `MPIDR_EL1.Aff0`) that arrive here wait
   in `wfe` for good. On `virt` they start powered off, and
   `Cores.startOthers()` starts each at `secondary_entry` instead (see
   [Cores](#cores)).
3. The kernel isn't position independent, so it compares where it's running
   (`adr`) with its link address. If they differ, it writes a panic message
   to the UART from assembly and stops. It does the same if the CPU can't
   use 4 KiB pages (`ID_AA64MMFR0_EL1.TGran4`).
4. FP and SIMD are allowed at EL1 (`CPACR_EL1.FPEN`), since both compilers
   use SIMD registers for copies.
5. The stack pointer is set, `TPIDR_EL1`, which holds the core's number
   (see [Cores](#cores)), is set to 0, `VBAR_EL1` points at the exception
   vectors, and `.bss` is zeroed.
6. The MMU and caches go on, before any Swift or C runs: compiled code may
   make unaligned accesses, which fault with the MMU off, when all memory
   is Device memory. The boot map is in `.bss`, with 39-bit addresses and
   the 4 KiB granule, and maps two GiBs one to one:
   - `0` to `0x40000000`, a 1 GiB block of Device-nGnRE memory that can't
     hold code. QEMU `virt` puts its devices there, the UART at
     `0x09000000` among them.
   - `0x40000000` to `0x80000000`, the first 1 GiB of RAM, as normal
     write-back cached memory. It holds the kernel and the device tree.
     A level 2 table maps it in 2 MiB blocks, except its first 4 MiB,
     which hold the kernel and are mapped in 4 KiB pages through two
     level 3 tables, so the guard page under each stack, the thread
     and core stacks included, can be left out.

   `Boot.S` invalidates the data cache over `.bss` and the stacks first,
   since it wrote them with the caches off.
7. `kmain` runs with the device tree's address. It prints the banner, then
   `Platform.start(bootArgument:)` panics unless the CPU is at EL1, which
   it isn't if QEMU emulates EL2 (`virtualization=on`), and reads the
   device tree, the cores included. The tree must be inside the RAM the boot map covers, and
   the console's UART and the GIC inside its device memory, or the boot
   stops with `Can't read the device tree.` and the reason.

The device tree reader in `Kernel/Core/DeviceTree.swift` checks the header,
accepts format version 17, and checks every offset and length before
reading it. From the tree it takes:

- **Memory**: every range in the `reg` of each `memory` node under the root,
  in the tree's order. With NUMA, QEMU gives one node per NUMA node.
- **Reservations**: the blob itself, each entry in the header's memory
  reservation block, and the `reg` of each child of `/reserved-memory`.
  A child with only a `size` asks the operating system to place it, so it
  isn't reserved anywhere yet and is left out. QEMU reserves nothing, so
  only the blob, 1 MiB at `0x44000000`, is reserved there.
- **The console**: the node `/chosen`'s `stdout-path` names, which must be
  a full path to a child of the root and compatible with `arm,pl011`.
  Output moves to that UART's address once it's read. Until then, it uses
  `0x09000000`, where `virt` puts it, so an earlier panic is still seen.
  Its first interrupt, in its `interrupts` property, must be on the root's
  interrupt controller, in the GIC's three cells, and a shared peripheral
  interrupt triggered on a rising edge or a high level: `<0 1 4>` on
  `virt`, which is GIC ID 33, level-triggered.
- **The interrupt controller**: the node whose `phandle` matches the root's
  `interrupt-parent`, which must be a child of the root, compatible with
  `arm,cortex-a15-gic` (a GICv2), and have two register ranges: the
  distributor at `0x08000000` and the CPU interface at `0x08010000` on
  `virt`. Its `#interrupt-cells` must be 3.
- **The cores**: each child of `/cpus` whose `device_type` is `cpu` and
  whose `status`, if it has one, is `okay`, by the MPIDR affinity in its
  `reg`, which `/cpus`'s `#address-cells` (1 or 2) sizes. The core the
  kernel booted on (`MPIDR_EL1`'s affinity fields) must be among them,
  and none may be listed twice.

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
   The first 4 MiB, which hold the kernel, are mapped in 4 KiB pages
   instead, through two page tables, so the guard page under each stack,
   the thread and core stacks included, can be left out.
3. `CR4` turns on PAE and SSE, `CR3` gets the page tables, `EFER.LME`
   allows long mode, and `CR0.PG` turns on paging, which enters it.
4. A 64-bit GDT is loaded, and a far jump starts 64-bit code, which points
   the GS base at entry 0 of `core_numbers`, so the core's number reads
   as 0 (see [Cores](#cores)).
5. The first core's TSS's interrupt stack table entry 1 is set to the
   exception stack, `ltr` loads the TSS, and the IDT's 32 exception entries are filled in,
   each using that entry. Entries 32 to 255, the interrupts, run on the
   interrupted code's stack. Then `kmain` runs with
   `start_info`'s address. After the banner,
   `Platform.start(bootArgument:)` reads the memory map from it, then
   the cores from ACPI's MADT.

QEMU's PVH loader writes `start_info` (version 1) and its memory map in low
memory, at `0x1580` and `0x15c8` with QEMU 11.1. The reader in
`Kernel/Core/StartInfo.swift` checks the magic number, needs version 1 or
newer for the memory map, and checks that `start_info` and the whole map lie
in the first 1 GiB, the only memory mapped, before reading either. It keeps
the entries of type 1, usable RAM, in the order given, and reserves
`start_info` and the map themselves, since they sit in that RAM. The
platform also reserves the first 1 MiB: the PC keeps its real-mode
interrupt table, BIOS data, and EBDA there, which the map doesn't always
mark, and keeping page 0 unused means a null pointer is never valid memory.

```
Memory 0x0000000000000000 to 0x000000000009fc00 (639 KiB)
Memory 0x0000000000100000 to 0x0000000007fdf000 (129916 KiB)
Reserved 0x0000000000001580 to 0x00000000000015b8 (1 KiB): PVH start_info
Reserved 0x00000000000015c8 to 0x00000000000016a0 (1 KiB): PVH memory map
Reserved 0x0000000000000000 to 0x0000000000100000 (1 MiB): first 1 MiB, for the BIOS
Usable 0x0000000000131000 to 0x0000000007fdf000 (129720 KiB)
```

With more than about 2 GiB, `q35` puts the rest above 4 GiB, as a third
range. Anything the reader can't read stops the kernel with
`KERNEL PANIC: Can't read PVH's start_info.` and a line saying why.

The cores come from ACPI's tables, through the reader in
`Kernel/Core/ACPI.swift`. QEMU leaves `start_info`'s `rsdp_paddr` at 0,
so the platform looks for the RSDP where section 5.2.5.1 of the ACPI
Specification says to: on 16-byte boundaries in the first 1 KiB of the
EBDA, whose segment is at `0x40E`, then in `0xE0000` to `0xFFFFF`, where
SeaBIOS puts it. From there it follows the XSDT, or the RSDT if the RSDP
is ACPI 1.0's or gives no XSDT, to the MADT, checking each table's
checksum and length first, and mapping a table in 2 MiB pages if it's
past the boot map. Each enabled Processor Local APIC and Local x2APIC
structure is a core, by its APIC ID. The core the kernel booted on (CPUID
leaf 1's initial APIC ID) must be among them, and none may be listed
twice. Anything it can't read stops the kernel with
`KERNEL PANIC: Can't read the cores from ACPI's tables.` and a line
saying why.

Output goes to COM1 (port `0x3F8`). Power-off writes ACPI sleep state S5 to
the PM1a control register at port `0x604`. That address and value are what
QEMU's `q35` machine with SeaBIOS uses; other machines need them read from
the ACPI tables. QEMU powers off a moment after the write, so the kernel
halts while it waits.

## Memory layout

`Platform.start(bootArgument:)` returns a `BootMemory`: the RAM the boot
loader reported, and the reservations within it. `findUsableMemory` in
`Kernel/Core/MemoryMap.swift` works out what's left:

1. `mapMemory` maps the RAM beyond the boot map and returns the RAM the
   kernel can reach, as [Mapping RAM](#mapping-ram) describes.
2. Each reachable range shrinks to whole 4 KiB pages.
3. The kernel image and every reservation are taken out, each grown to
   whole pages.

The kernel prints all three at boot. On aarch64 with 128 MiB:

```
Memory 0x0000000040000000 to 0x0000000048000000 (128 MiB)
Reserved 0x0000000044000000 to 0x0000000044100000 (1 MiB): device tree
Usable 0x0000000040000000 to 0x0000000040080000 (512 KiB)
Usable 0x00000000400a6000 to 0x0000000044000000 (64872 KiB)
Usable 0x0000000044100000 to 0x0000000048000000 (63 MiB)
```

The first 512 KiB holds the four instructions QEMU used to jump to the
kernel, which nothing needs once the kernel runs. If the usable memory
splits into more than 16 ranges, the boot stops with
`KERNEL PANIC: The usable memory splits into more than 16 ranges.` rather
than losing some of it.

| | aarch64 | x86_64 |
| --- | --- | --- |
| Kernel loads at | `0x40080000` | `0x100000` (1 MiB) |
| Boot loader's data | Device tree at `0x44000000` with 128 MiB of RAM | `start_info` at `0x1580`, its memory map at `0x15c8` |
| Stack | 64 KiB, after `.bss` and a 4 KiB guard page | 64 KiB, after `.bss` and a 4 KiB guard page |
| Exception stack | 16 KiB, after the stack and a 4 KiB guard page | 16 KiB, after the stack and a 4 KiB guard page |
| Thread stacks | 32 of 32 KiB, after the exception stack, each over a 4 KiB guard page | 32 of 32 KiB, after the exception stack, each over a 4 KiB guard page |
| Core stacks | 7 slots of 40 KiB, after the thread stacks, one for each core after the first: a 16 KiB stack and a 16 KiB exception stack, each over a 4 KiB guard page | The same |
| Boot map | 16 KiB in `.bss`: devices, and 1 GiB of RAM, its first 4 MiB in 4 KiB pages | 20 KiB in `.bss`: the first 1 GiB, its first 4 MiB in 4 KiB pages |
| Page table pool | 4 level 2 tables, 16 KiB | 15 page directories, 60 KiB |
| Image size, with stacks | 1048 KiB | 1096 KiB |

The kernel must end within the first 4 MiB of RAM, which `linker.ld`
checks, since that's what the boot map maps in 4 KiB pages.

### Mapping RAM

Each `Boot.S` maps enough to run Swift: `Platform.mappedMemory`, the first
1 GiB of the address space on x86_64 and the first 1 GiB of RAM on aarch64.
`mapMemory` in `Kernel/Core/Paging.swift` adds the rest of the RAM the boot
loader reported, before the page allocator starts:

- Each RAM range splits at the end of the boot map. The part inside is
  reachable as it is. The part above is cut at `Platform.memoryLimit` and
  shrunk inward to whole 2 MiB pages, and `Platform.mapRAM` maps it one to
  one as cached memory. RAM below the boot map, where aarch64 has its
  devices, isn't used.
- aarch64 maps whole GiBs as 1 GiB blocks in the boot map's level 1 table,
  and the rest as 2 MiB blocks in level 2 tables. x86_64 maps 2 MiB pages
  in page directories under the boot map's page directory pointer table.
  1 GiB pages would need a CPU feature QEMU's default x86_64 CPU lacks.
- New tables come from a fixed pool in each `Boot.S`'s `.bss`, since the
  page allocator keeps its records in the RAM being mapped. x86_64's pool
  has a directory for every GiB up to its 16 GiB limit. aarch64's limit is
  512 GiB, what its 39-bit addresses reach, and its four tables cover the
  partial GiBs at the ends of two RAM ranges.
- Holes between RAM ranges, such as x86_64's PCI hole below 4 GiB, stay
  unmapped, so a stray pointer into them faults.

On x86_64, `Platform.start` also maps the 2 MiB page holding the local
APIC's registers, uncached, at the address in the `IA32_APIC_BASE` MSR
(`0xFEE00000` on QEMU), and keeps it in `Platform.localAPIC`, and the
2 MiB page holding the I/O APIC's, at `0xFEC00000`.

RAM that isn't mapped, at the partial 2 MiB page ending a range or past
the limit, is reported at boot. On x86_64 with `-m 5000M`:

```
Memory 0x0000000000100000 to 0x000000007ffdf000 (2095996 KiB)
Memory 0x0000000100000000 to 0x00000001b8800000 (2952 MiB)
Unmapped 1916 KiB of RAM, in partial 2 MiB pages or past the page tables' limit
Usable 0x000000000012a000 to 0x000000007fe00000 (2093912 KiB)
Usable 0x0000000100000000 to 0x00000001b8800000 (2952 MiB)
```

### The page allocator

`kmain` hands the usable memory to the page allocator in
`Kernel/Core/PageAllocator.swift`, the global `pageAllocator`, which hands
out runs of whole pages:

- Each usable range is a zone. A zone's first pages hold one byte of state
  for each of its other pages, so the allocator needs no memory beyond what
  it manages: one page of records for every 4096 pages, 9 pages for
  aarch64's 128 MiB.
- An allocation is a run of pages in one zone, found first fit, at any
  power-of-two alignment from a page up. Its first page is marked as the
  start and the rest as continuations, so freeing needs only the address.
- Freeing an address that isn't the start of an allocation, such as a page
  freed already, panics with `KERNEL PANIC: Can't free these pages.` and a
  line saying why, rather than letting two owners share a page.
- Pages aren't cleared when they're handed out.

```
Pages 32465 free (129860 KiB), 9 holding the page allocator's records
```

Test kernels set up the same allocator before their suite runs.

### The heap

Embedded Swift allocates through `posix_memalign` and frees through `free`,
which `Kernel/Core/Heap.swift` provides on top of the page allocator:

- Requests of up to 1024 bytes, at up to 1024-byte alignment, get a block
  of 16, 32, 64, 128, 256, 512, or 1024 bytes. A page of blocks holds one
  size, behind a 56-byte header that marks the page and has one bit for
  each block, and each block is aligned to its own size. The heap keeps,
  for each size, a list of its pages with a free block, and gives a page
  back to the page allocator when its last block is freed.
- Anything larger or more strictly aligned takes whole pages from the page
  allocator.
- `free` checks the pointer before it writes anything: a page-aligned
  pointer must start a run of pages, and any other must be a block in use
  on a one-page allocation that carries the heap's mark. Anything else
  panics with `KERNEL PANIC: Can't free this heap memory.` and the reason.
- Running out panics with `KERNEL PANIC: Out of memory.`, the size asked
  for, and the pages free. `posix_memalign` never returns `ENOMEM`:
  Swift would only trap on it, and a trap doesn't say why. It does return
  `EINVAL` for an alignment POSIX doesn't allow.

Swift's `String` needs Unicode data to compare, count characters, and
change case. The Makefile links `libswiftUnicodeDataTables.a` from the
toolchain, and `--gc-sections` keeps only the tables a kernel uses: a
kernel using `String` is about 750 KiB larger. `Dictionary` and `Set` seed
their hashing from `arc4random_buf`, which `Kernel/Runtime/Runtime.c`
provides with a fixed sequence, so a `Dictionary`'s order is the same on
every run. Both allocators are guarded by `memoryLock` (see
[Locks](#locks)). Interrupt handlers still never allocate.

## Cores

`Cores`, in `Kernel/Core/Cores.swift`, records the cores
`Platform.start` finds: the device tree's `/cpus` on aarch64, and ACPI's
MADT on x86_64, by their hardware IDs, MPIDR affinity and APIC ID, which
it keeps in `core_hardware_ids`, in `Kernel/Runtime/Cores.c`. `make run`
and the suites boot QEMU with `-smp 4`, so there are four. The kernel runs
on at most 8 (`Cores.capacity`, and `CORE_CAPACITY` in `Bridge.h`): a
machine with more keeps the first 8 it lists, counting the rest, and the
boot prints both.

Each core has a number: 0 for the core the kernel booted on, then the
rest in the order the firmware lists them. A core reads its own number
from a register only the kernel uses, so it costs one instruction and
needs no lock: `TPIDR_EL1` on aarch64, and on x86_64 the GS base, which
points at the core's entry in `core_numbers`, in
`Kernel/Runtime/Cores.c`, so `%gs:0` is its number. Each `Boot.S` sets
the first core's before any Swift runs, since spin locks use it.

Once the timer ticks, `kmain` calls `Cores.startOthers()`, which starts
the rest one at a time, each on its own stack and exception stack from
the core stacks in `linker.ld`:

- **aarch64**: PSCI `CPU_ON`, through `hvc`, starts the core at
  `secondary_entry` in `Boot.S`, with its number as the context ID in
  `x0`. It sets `TPIDR_EL1`, its stack, and `VBAR_EL1`, and turns the MMU
  on with the first core's boot map.
- **x86_64**: `Platform.startCore` copies `ap_trampoline` from `Boot.S` to
  `0x8000`, in the first 1 MiB the kernel never hands out, and sends the
  core INIT, then two startup IPIs with vector `0x08`, as the SDM's
  multiprocessor protocol does. The core starts there in real mode and
  goes straight to 64-bit mode with the boot map, then `ap_long_mode`
  looks its APIC ID up in `core_hardware_ids` to find its number, sets the
  GS base, its stack, and its own TSS, whose interrupt stack table entry
  1 is its exception stack, and loads the IDT.

Each then calls `core_main`, which sets up its side of the interrupt
controller and its own timer, at the first core's rate, sets its bit in
the running cores, and starts running threads with its idle thread (see
[Threads](#threads)). Each core counts its own ticks, in
`Cores.ticks(of:)`, and preempts its own thread; only the first core's
move `Clock`. The first core waits up to a second for each, sleeping
meanwhile, and a core that doesn't start is reported, and the boot goes
on without it:

```
Core 2 didn't start.
  hardware ID 0x0000000000000002
```

```
Cores 4, booted on hardware ID 0
...
Cores 4 running
```

## Locks

State shared between threads and interrupt handlers, and, once more
cores run, between cores, is guarded by a `SpinLock`, in
`Kernel/Core/SpinLock.swift`. A core that finds one held spins until it's
free. It holds it with interrupts disabled, as in xv6 and Haiku, so an
interrupt handler on the same core never waits for a lock the code it
interrupted holds: `withLock(_:)` disables them and puts them back after,
and `acquire()` checks they already are.

The lock belongs to the core, not the thread. The thread table's lock is
held across a switch: the thread switching away takes it, and the thread
switched to releases it, so no thread is seen half switched. A thread that
hasn't run before releases it first thing, in `thread_entry`.

| Lock | Guards | Order |
| --- | --- | --- |
| A `BoundedQueue`'s own | Its items | Before the thread table's |
| The thread table's, in `Threads` | Every thread's entry, and the switch | After a queue's, before `memoryLock` |
| `memoryLock` | The heap and the page allocator | Last: nothing is taken while it's held |
| The console's output lock | Writing one call's text | Nothing is taken while it's held |

A thread that blocks waiting for a queue's item uses
`Threads.block(_:releasing:)`, xv6's `sleep(chan, lk)`: it takes the
table's lock, then lets go of the queue's, so an item added in between
still finds it waiting, and takes the queue's back when it wakes.

As in Haiku, misuse stops the kernel rather than deadlocking quietly:

| Panic | Cause | Suite |
| --- | --- | --- |
| `A spin lock was taken with interrupts on.` | `acquire()` with interrupts enabled | `SpinLockInterruptsOn` |
| `A core took a spin lock it already holds.` | Taking a lock again on the same core | `SpinLockTakenTwice` |
| `A core released a spin lock it doesn't hold.` | Releasing a lock that's free or another core's | `SpinLockNotHeld` |
| `A spin lock was held too long.` | Spinning 100 million times, Haiku's `SPINLOCK_DEADLOCK_COUNT`: about 2 seconds under QEMU on aarch64 and 20 on x86_64 | `SpinLockHeldTooLong` |

During a panic, the console writes without its lock, which whatever
panicked may hold.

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

Neither architecture touches the stack that faulted. On aarch64 the
handler moves to the exception stack before using any stack. On x86_64
the CPU pushes its exception frame first, so every exception's IDT entry
names interrupt stack table entry 1, which makes the CPU move to the exception
stack before pushing. A fault with a bad stack pointer is reported like
any other, as the `BadStack` suite checks, instead of faulting again
while the frame is pushed. Every exception starts over at the top of the
exception stack, which is safe only because no exception returns.
Interrupts, which do return, run on the interrupted code's stack instead.

Under each stack is a 4 KiB guard page the boot map leaves out. Running
off the end of a stack faults there, and the handler reports
`KERNEL PANIC: Stack overflow.` instead of a page fault or data abort,
with a line saying which stack overflowed: the boot stack, the exception
stack, a thread stack by its slot in the pool, or a core's stack or
exception stack by its number. The `StackOverflow`
suite checks the boot stack, and `ThreadStackGuard` the last slot in the
pool.

A panic stops the other cores first. Each running core but the one
panicking is sent an interrupt that halts it once `Cores.isStopping` is
set: software-generated interrupt 2 through the GIC on aarch64, and a
non-maskable interrupt on x86_64, which reaches a core even with its
interrupts disabled. x86_64 sends it to each running core by its APIC ID:
sent to all but itself, it would reach cores past the capacity that were
never started too, and QEMU resets the machine when one of those takes
it. An aarch64 core waiting for a spin lock with
interrupts disabled can't take it, so a core waiting for a lock halts by
itself once another core has panicked, since the panicking core may hold
the lock. The `StoppingCores` suite checks the other cores stop ticking.

A panic that starts while another is being written, on its own core or
another, halts without writing, so a console that faults can't loop
forever. When more than one core is running, a panic's next-to-last
line names the core it happened on, `  on core 2`, before the line
naming the thread, which the `CorePanic` suite shows for a thread on
another core. In a test kernel, a panic stops QEMU instead of halting.

[development.md](development.md#reading-a-panic) shows how to read one.

## Interrupts

`kmain` calls `Platform.startInterrupts()` once the page allocator is set
up, and test kernels do the same before their suite runs, so every suite
runs with interrupts on.

- **aarch64**: the GICv2 the device tree names. Every interrupt is
  disabled and cleared and given the same priority, then the distributor
  and the CPU interface are turned on. The console's interrupt is
  configured with its trigger, sent to this core, and enabled, and
  `PSTATE.I` is cleared.
- **x86_64**: SeaBIOS leaves the legacy 8259 PICs sending their timer on
  vector 8, where the CPU's double fault is, so they're moved to vectors 32
  to 47 and masked, and the local APIC's LINT0 pin, which carries them, is
  masked too. The local APIC is turned on with spurious vector 255. The
  I/O APIC, at q35's `0xFEC00000`, takes the PC's device interrupt lines;
  its version register must read 0x10 to 0x20, with at least 16 lines.
  COM1's ISA line, 4, is sent to vector 80 on this core, edge-triggered
  and active high, as ISA lines are. Then `sti` enables interrupts.

Routing an interrupt the controller doesn't have, or finding no I/O
APIC, stops the kernel with `KERNEL PANIC: Can't route a device's
interrupt.` and a line saying which, as the `BadInterruptRoute` suite
checks. The `InterruptRouting` suite checks the console's interrupt as
each controller holds it.

Each architecture sends every interrupt to `arch_interrupt` in its
`Interrupts.swift`, on the stack of the code it interrupted, with
interrupts masked so they don't nest. Unlike an exception, an interrupt
returns, so the entry code in `Boot.S` saves every register a Swift
function may change, including the SIMD registers, which Swift copies
through: x0 to x18, x29, x30, all of v0 to v31, FPSR, FPCR, `ELR_EL1`, and
`SPSR_EL1` on aarch64, and the nine caller-saved registers and the
`fxsave` state on x86_64. The return is `eret` or `iretq`.

The timer's handler calls `Threads.preemptIfDue()` last, after the end
of interrupt, which may switch to another thread. The interrupted
thread's saved registers stay on its own stack, and the handler returns
through them when that thread runs again. The end of interrupt has to
come first: until it does, the GIC or the local APIC holds back other
interrupts, the next tick included.

The real kernel expects the timer's interrupt and the console UART's,
whose handler gives each byte received to the console. Test
kernels also take one a suite sends itself, through
`Platform.sendTestInterrupt()`, which runs `TestInterrupt.handler` so a
suite can run code in an interrupt handler: software-generated
interrupt 1 on aarch64, and vector 65 on x86_64. Any other panics with
`KERNEL PANIC: Unexpected interrupt` and its GIC interrupt ID or vector,
as the `UnexpectedInterrupt` suite checks by sending the core one, except
spurious interrupts, which both controllers send by design and which are
ignored: GIC IDs 1020 to 1023, and vector 255.

### The timer

Right after interrupts, `Platform.startTimer(ticksPerSecond:)` starts a
timer ticking 100 times a second, `Clock.ticksPerSecond`, and the boot
prints `Timer ticking at 100 Hz`. Each tick's interrupt adds one to
`Clock.ticks` in `Kernel/Core/Clock.swift`, an atomic from the
toolchain's Embedded `Synchronization` module, so code waiting for a
tick reads it again each time.

- **aarch64**: the generic timer's EL1 virtual timer, GIC interrupt ID 27,
  at the frequency `CNTFRQ_EL0` gives. Each tick sets
  the next deadline one interval after the last in `CNTV_CVAL_EL0`, so the
  time handling takes doesn't add up.
- **x86_64**: the local APIC's timer, in periodic mode on vector 48. Its
  rate isn't given anywhere QEMU's default CPU reports, so the boot counts
  how far it gets while the PIT's channel 2, which runs at a fixed
  1.193182 MHz, counts 50 ms, and sets its period from that.

`Platform.waitForTick()` waits for the next tick, and panics with
`KERNEL PANIC: The timer isn't ticking.` if none comes in about ten
ticks' time, measured by something that runs without interrupts: the
generic timer's count, or the PIT. The boot waits for the first tick this
way, so a timer that never fires stops the boot instead of hanging
whatever waits for it later. The `StoppedTimer` suite checks the panic.

`Clock.uptime` is the milliseconds since the timer started, as of the
last tick, so it moves in steps of 10 ms. `Clock.sleep(milliseconds:)`
blocks the running thread until enough ticks have passed, so other
threads run meanwhile, or the core rests if none is ready. It can't tell
how far into the current tick it starts, so it waits one tick more than
the time needs, and lasts at least as long as asked and up to 10 ms
longer, and a tick more for each ready thread whose turn comes first
once it wakes. The `Time` suite checks both, and the tick rate itself,
against the generic timer's count or the PIT, which don't depend on
interrupts.

## Threads

`Kernel/Core/Threads.swift` keeps a table of 33 threads, in static
storage rather than on the heap, so the scheduler, which runs in
interrupts, never allocates, and the panic path doesn't depend on the
heap. Entry 0 is the boot thread, which `kmain` runs on, using the boot
stack, and records as running with `Threads.setUp()`. Entry `n` runs on
slot `n - 1` of the pool `linker.ld` lays out: 32 slots, each a 4 KiB
guard page with a 32 KiB stack above it.

Every core runs threads from the one table, as in xv6, rather than a
queue of its own, as in Haiku, by my decision: each core keeps only the
entry of the thread it's running, and any core takes any ready thread
in its turn, so a thread may run on a different core each time. The
table's lock, held across a switch, is what makes that safe: a thread
that switches away is marked ready before it's off its stack, but no
other core can pick it until the switch is done and the lock released.

A thread can be pinned to one core, with `Threads.start(name:onCore:_:)`,
and then runs only there. The boot thread is pinned to the first core,
where `kmain` set up the timer that moves `Clock` and the devices'
interrupts, and suites that check what one core does pin their threads
there too. Pinning to a core that isn't running panics with `A thread
was pinned to a core that isn't running.`, which the `BadPin` suite
checks.

`Threads.setUp()` also starts an idle thread for each core, in entries 1
on, each pinned to its own: `Threads.idle(ofCore:)`, and `Threads.idle`
for the first. With four cores, that leaves 28 entries for other
threads. The first core's idle thread starts like any other; each other
core starts its own from `core_main`, with `Threads.runOnThisCore()`,
leaving the stack it started on for good. An idle thread runs only when
the running thread can't carry on and no other is ready, and rests the
core with `wfi` or `hlt` until an interrupt. It waits with interrupts still
disabled, through `arch_idle_wait`, so an interrupt that wakes a thread
just after the idle thread looked for one still ends the wait: `wfi`
wakes for a masked interrupt that's pending, and `sti` lets one in only
after the `hlt` that follows it. It runs a plain function rather than a
closure, since storing a closure in the table allocates, so the
kernel's own threads need nothing from the heap.

A thread blocks by recording what it waits for in its own entry,
`ThreadState.blocked(WaitReason)`, as Unix's sleep and wakeup do, rather
than joining a queue, so waking means scanning the table's 33 entries
and ending a blocked thread leaves nothing to tidy. It checks whether to
block and blocks with interrupts off, so the wakeup can't land in
between. A woken thread checks again, since another may have got there
first. There are three reasons for now:

- `.time(tick)`, from `Clock.sleep`. Each of the first core's ticks,
  `Clock.tick()` calls `Threads.wakeSleepers(now:)` in the timer's
  interrupt, which wakes every thread whose time has come.
- `.ending(thread)`, from `Threads.join(_:)`. A thread that ends wakes
  everything joining it, and so does detaching it, after which a joiner
  throws `ThreadError.notJoinable`. When several threads join one, the
  first to run gets how it ended, and the rest throw `noSuchThread`.
- `.item(queue)`, from `BoundedQueue.take()`, described below.

`BoundedQueue`, in `Kernel/Core/BoundedQueue.swift`, is a first-in,
first-out queue of a fixed number of items, kept in place in a ring, that
hands work from one thread, or an interrupt handler, to another. `add`
never blocks or allocates: when the queue is full it returns false and
the item is dropped, which suits input, where waiting isn't possible in
an interrupt. It wakes every thread taking from the queue, and `take`
blocks until there's an item. It's a class, so every user shares one
queue and a waiting thread's reason names it by `ObjectIdentifier`.
Making one allocates, so a queue an interrupt handler adds to must be
made before that interrupt can arrive. The `BoundedQueue` suite checks
the order, a full queue, blocking, several takers, and adds from the
test interrupt, counting the heap's allocations to show it allocates
nothing there.

The console keeps what arrives on the serial port in one such queue, of
256 bytes, which `kmain` makes with `Console.prepareInput()` before
interrupts are on. It's the boot's first heap allocation; writing to the
console still needs no heap. `Console.received(_:)` adds a byte, and counts it in
`Console.droppedInput` if the queue is full, and `Console.read()` blocks
until there's a byte to take. Bytes come as sent, with no echo or line
editing. The `ConsoleInput` suite checks the queue, from the test
interrupt.

`Platform.startSerialInput()`, which `kmain` calls once interrupts are
on, turns on the UART's receive interrupt, and its handler hands every
byte waiting to `Console.received(_:)`:

- **aarch64**: the PL011's receive and receive-timeout interrupts
  (`UARTIMSC` bits 4 and 6), with `UARTEN` and `RXE` set in `UARTCR`. The
  handler clears the interrupts before it drains the UART, since a byte
  that arrives while it drains must raise them again.
- **x86_64**: COM1's received-data interrupt (`IER` bit 0), with `OUT2`
  set in `MCR`, which a PC needs to pass the interrupt on. Its FIFO stays
  as the firmware left it, since turning it on or off clears what's
  already been received.

The `SerialInput` suite reads a line `osmium-test` sends, and checks what
happens when more arrives than the queue holds.

A thread that becomes ready, because it started or something woke it,
sends every other core that's resting in its idle thread the wake
interrupt, so one takes it at once rather than at its next tick:
software-generated interrupt 3 through the GIC on aarch64, to the core's
bit in the GIC's target list, which each core records as it starts, and
vector `0xF0` to the core's APIC ID on x86_64. Its handler ends the
interrupt and calls `Threads.preemptIfDue()`, and the idle thread, whose
wait it ended, looks for a thread to run. A woken core that can't run
the thread, because it's pinned elsewhere, rests again.

`Threads.list()` gives every thread in the table, with its ID, name,
state, ticks, and the core a running thread is on, as they were at one
moment: it copies the table holding its lock, then builds the list after, so the scheduler isn't held
up while it allocates. The shell's `threads` command uses it, as a
desktop's task list will.

Each core's timer interrupt counts its tick against the thread running
on that core, with `Threads.tick()`, which `Threads.ticksRun(of:)`
reports, a measure of the processor time each thread has had. An idle
thread's count is the time its core rested. The `Blocking` suite checks sleeping, blocking joins,
waking, and the counts.

The timer preempts threads, on each core. Each thread that's switched to
gets a time slice from the policy, one tick with `RoundRobin`, and the
tick that ends it marks the thread's turn over. A tick on a core whose
idle thread runs while a thread it may take is ready ends the idle
thread's turn at once. The interrupt handler then switches to the next
ready thread, or lets the thread carry on with a new turn if none is
ready. So threads that never yield still share the cores, and a
sleeping thread runs within a tick of its time.

Since any thread can be preempted, state threads share is changed
holding a spin lock (see [Locks](#locks)): the thread table, the heap in
`posix_memalign` and `free`, each bounded queue, and the console, where
each `Console.write` call's text comes out whole, though a line made of
several calls can mix with another thread's. A panic disables interrupts
and stops the other cores first, so nothing else runs while it's
written. The `Preemption` suite checks that spinning threads share
the cores fairly, that a sleeper wakes on time beside one, that every
register survives preemption, and that three threads allocating at once
leave the heap intact; without the heap's critical sections, that last
test ends in `KERNEL PANIC: Can't free this heap memory.`

Which ready thread runs next, and for how long, is a policy, kept apart
from the mechanism that switches threads, as in Haiku's scheduler modes.
`SchedulingPolicy` in `Kernel/Core/SchedulingPolicy.swift` is the
protocol, and `Threads.Policy` picks the one built in, `RoundRobin`:
every ready thread in turn, in order round the table, one tick each. An
idle thread, or a thread pinned to another core, is never offered to the
policy.

Code that mustn't be interrupted on its own core runs inside
`withInterruptsDisabled`, in `Kernel/Core/CriticalSection.swift`, which
puts interrupts back as it found them, so calls can nest. Other cores
carry on, so state they could share is guarded by a spin lock instead.

`Threads.start(name:onCore:_:)` takes a name, optionally a core to pin
it to, and a closure that returns a status, prepares the thread's
stack, marks it ready, wakes a resting core, and returns a
`ThreadID`, or throws `ThreadError.tableFull` if every entry is taken.
An ID carries its entry's generation, which goes up each time the entry
is reused, so an ID for a thread that's gone never names the one that
took its place. A thread runs until it calls `Threads.yield()`, blocks,
ends, or the timer preempts it, as described below.

A thread ends when its closure returns or it calls
`Threads.exit(status:)`, recording `ThreadEnd.returned(status:)`, or
when another thread ends it with `Threads.end(_:)`, recording
`ThreadEnd.ended`. `end` works on a thread wherever it is, ready or
blocked, since a blocked thread's reason is in its own entry, and wakes
anything joining it. A thread running on another core can't be stopped
from here, so `end` marks it ending, sends that core the wake interrupt,
and blocks: the core ends the thread in the interrupt's handler, or, if
the thread switches away first, `end` ends it then. It returns once the
thread has ended either way. It refuses the boot thread and the idle
threads, which never end, and the thread calling it, which uses `exit`
instead.
The ended thread never runs again, so what it allocated is leaked and
what it held is never released, except the closure of a thread that
hadn't started yet. The `Ending` suite checks ending busy, sleeping,
joining, and queue-blocked threads, and the refusals, and the `Threads`
suite a thread spinning on another core.

A thread that has ended keeps its entry until another thread calls
`join`, which blocks until it ends, returns how it ended, and gives the
entry back. A thread that nothing will join can be detached with
`Threads.detach(_:)`, and then gives its entry back itself as it ends:
it holds the table's lock until the switch away from its stack is done,
and starting a thread takes the lock, so nothing can start one on that
stack before then. `join` and `detach` throw
`ThreadError` for a thread that's gone, a thread joining itself, and the
boot thread or a detached thread, which can't be joined.

Each thread has a name of up to 32 bytes of UTF-8, kept in the table
rather than on the heap, and cut before a character that doesn't fit
whole. The boot thread is called `boot`. Every panic ends with a line
naming the thread that was running, such as `  on thread deep`, which the
`ThreadStackOverflow` suite shows for a thread that runs out of stack.

A thread that isn't running keeps a frame at the top of its stack with
every register a function must keep, saved by `arch_switch_threads` in
`Boot.S`, and the table keeps only its stack pointer, in
`thread_stack_pointers` in `Kernel/Runtime/Threads.c`, since the switch
writes it and needs an address that never moves.

- **aarch64**: x19 to x29, x30 as the return address, d8 to d15, the low
  halves of v8 to v15 the AAPCS64 says a function keeps, and FPCR, whose
  rounding and other mode bits it keeps too. 176 bytes.
- **x86_64**: rbx, rbp, r12 to r15, the return address, MXCSR, and the
  x87 control word. 64 bytes.

Everything else a function may change is already saved by the caller of
`arch_switch_threads`, as for any call. Interrupts are off during the
switch. A thread that hasn't run gets the same frame from
`arch_prepare_thread_stack`, with `thread_start` as its return address,
which calls `thread_entry` in Swift: it turns interrupts on, runs the
closure, and ends the thread with `Threads.exit(status:)`. A thread that
ends when no other thread could ever run again, only the idle threads,
panics with `KERNEL PANIC: No thread is left to run.` rather than idling
forever. The `NoThreadLeft` suite checks it, and the
`Threads` suite checks that the registers survive a switch by running
three threads that each fill them, and the rounding mode, with their own
pattern before yielding to one another.

## The shell

Once the boot is done, `kmain` starts the shell in a thread called
`shell` and waits for it, which is for good: the shell ends only by
turning the machine off. The shell, in `Kernel/Shell/`, shows a prompt
(`osmium> `), reads a line from its terminal, splits it into words at
spaces, and runs the command the first word names, with the rest as its
arguments. A word it doesn't know is named back, with a pointer to
`help`.

Commands are a table, `Shell.commands` in `Commands.swift`, as in
Haiku's kernel debugger: each is a name, a one-line summary that `help`
lists, and a function:

| Command | Does |
| --- | --- |
| `help` | Lists the commands |
| `version` | Shows the version, the architecture, and the machine |
| `uptime` | Shows the time since the boot, as hours, minutes, seconds, and milliseconds, and the tick count |
| `mem` | Shows the pages in use and free, the heap's allocations, and the input waiting and dropped |
| `threads` | Lists each thread: its number, its state (`ready`, `running`, `sleeping`, `waiting`, `joining <number>`, or `finished`), its processor time, and its name |
| `kill <number>` | Ends the thread with that number, with `Threads.end(_:)`. It refuses the boot and idle threads, and its own |
| `sleep <milliseconds>` | Blocks the shell for that long, up to a day |
| `panic` | Panics, with "Panic requested from the shell." |
| `fault` | Reads `Platform.memoryLimit`, which is never mapped, so the exception handler panics with a data abort on aarch64 and a page fault on x86_64 |
| `poweroff` | Turns the machine off |

A number is digits only, and one too large for a `UInt` is refused, not
wrapped. A thread `kill` ends stays `finished` in the list, since nothing
joins it.

The shell is generic over a `Terminal`, a small protocol that reads a
byte and writes one, so which terminal it runs on is picked when the
kernel is built, with no runtime dispatch. The real kernel's is
`SerialTerminal`, over the console; a screen and keyboard can be another.
Lines are bytes, up to 128 of them, and command names ASCII, so the shell
needs no `String`.

`LineEditor`, in `LineEditor.swift`, builds each line from bytes as
they're typed, and shows the typing, since a serial terminal shows
nothing itself:

- Enter, as `\r`, `\n`, or `\r\n`, ends the line.
- Backspace, as DEL (0x7F) or BS (0x08), removes the last character,
  all of its UTF-8 bytes, and erases it with BS, a space, and BS.
- Ctrl-U clears the line.
- Escape sequences, such as the arrow keys', are read and dropped:
  `ESC [` up to its final byte, `ESC O` and one byte, or ESC and one
  byte.
- A character that doesn't fit is dropped whole, and rings the bell.
  Other control bytes are dropped.

Erasing assumes each character takes one column, which wide characters,
such as most CJK ones, don't. There's no history, and no moving the
cursor within the line.

The `LineEditor` suite types into an editor directly. The `Shell`,
`ShellEditing`, and `ShellCommands` suites drive the shell with input from `osmium-test`,
through a `RecordingTerminal` that keeps what the shell writes for the
suite to check. `ShellPanic`, `ShellFault`, and `ShellPowerOff` each run
the command that ends the suite: the first two expect their panic, and
the last expects QEMU to exit with `SUITE EXPECT POWER OFF`.

## Current limits

- **One address space, mapped one to one.** RAM is mapped at its own
  address, in pages of 2 MiB or larger, up to 16 GiB on x86_64 and 512 GiB
  on aarch64. Code and data aren't protected from each other: everything
  is writable and, except aarch64's devices, executable.
- **Guard pages catch only small steps.** Each stack has one unmapped
  4 KiB page under it. Nothing probes the stack, so a function whose
  frame is larger than 4 KiB can step over the guard page and write
  below it unnoticed. An overflow of the exception stack during a panic
  halts without a message, like any panic during a panic.
- **One table for every core.** Every core takes threads from one
  table, under one lock, which every switch, tick, and wakeup on every
  core waits for, so it won't scale far past the 8 cores the kernel
  runs on. A thread isn't kept on the core whose caches hold its data. On x86_64, a core whose APIC ID is past 255 can't be started,
  since it starts through the xAPIC's 8-bit destinations, and the
  startup code at `0x8000` assumes that page is free, as it is on QEMU.
- **Every thread gets the same turn.** There are no priorities, so a
  thread that matters more, such as one reading input, waits its turn
  behind busy ones, up to a tick each. Two threads joining each other
  wait forever, as in Haiku, which refuses only a thread joining itself.
  A thread that ends without being joined or detached keeps its entry,
  so 28 such threads fill the table on four cores.
  A thread that calls `Threads.exit(status:)` from inside other calls
  releases nothing those calls held.
- **Ending a thread leaks.** A thread ended with `Threads.end(_:)` never
  releases what it allocated or held, and a change it was making to
  shared state outside a critical section stays half done, until apps
  have memory and resources of their own to take back.
- **One fixed tick rate.** The timer ticks 100 times a second, whether
  anything needs it or not, so nothing can wait for less than 10 ms, and
  `sleep` may last up to 10 ms longer than asked. `sleep` counts ticks
  rather than checking a second clock, so if the timer
  stopped after the boot checked it, a sleep would never end. The
  x86_64 timer is measured once at boot, against QEMU's PIT; a machine
  without one stops with a panic saying the PIT didn't finish.
- **QEMU only.** The power-off methods, x86_64's COM1, the I/O APIC's
  address and COM1's line on it, which ACPI's MADT would give, and the
  load addresses are QEMU's `virt` and `q35` machines. Nothing has run on real
  hardware. ACPI's tables are read only for the MADT's cores.
- **No allocation before the page allocator, during a panic, or in an
  interrupt.** Code that runs before `kmain` sets up `pageAllocator`, the
  panic and exception paths, and interrupt handlers use structs,
  `StaticString`, and `InlineArray` only.
- **Hashing isn't seeded randomly.** `arc4random_buf` returns the same
  bytes every boot, so `Dictionary` and `Set` are open to hash flooding if
  they ever hold untrusted input.
- **The device tree reader reads little.** It takes the memory, the
  reservations, the console, and the interrupt controller. The console
  must be a PL011 that's a child of the root, named by a full path, the
  interrupt controller a GICv2 that's a child of the root, and
  `/reserved-memory` can't use `ranges` to translate addresses.
- **GICv2 only on aarch64.** QEMU's `virt` uses one by default; with
  `gic-version=3` the boot stops with `Can't read the device tree.`
- **aarch64 PSCI** is called through `hvc`, which is right for `virt`
  without EL2 or EL3; other setups need `smc`.
