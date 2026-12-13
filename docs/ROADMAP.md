# Osmium roadmap

> **Last updated:** 2026-12-13 · **Latest release:** 0.3, Rigil Kentaurus, complete, not yet tagged · **In development:** 0.4, Arcturus

Where Osmium is going: the release in development, the ones after it, and
ideas not yet given a release. How the kernel works today, and what it can't
do yet, is in [architecture.md](./architecture.md#current-limits).

## How Osmium releases

Osmium is a hobby operating system, planned in releases.

- **No schedule.** A release ships when its milestones land, not on a date.
- **Versions** use feature bands: `0.2` is the release, each milestone in it
  takes a band (`0.2.1xx`, `0.2.2xx`, ...), and the last two digits count
  commits within the band. A build's version is the base in `GitVersion.txt`
  at the repository root plus every commit since that file last changed,
  worked out by the Makefile and printed by the kernel at boot.
  `GitVersion.txt` moves to a milestone's band (`0.2.200`) when work on it
  begins; a new release (`0.3.100`) waits for my word. Versioning arrives in
  0.2.1xx, so 0.1 has no bands.
- **Stages.** A release is *considered* (a theme and candidate features),
  then *in development* (bands with checklists), then *released*: tagged
  (`v0.2.104`), with notes in `docs/releases/`.
- **Support.** Until 1.0, only the latest release is supported.
- **1.0** is whenever I feel Osmium is ready. There's no gate for it.
- **Names.** Each release has a code name, and the milestones in it plain
  ones. Code names are the brightest stars, in order of how bright they look
  from Earth, by their IAU names: Sirius, Canopus, Rigil Kentaurus, Arcturus,
  Vega, Capella, Rigel, Procyon, and on down the list.

Keep it current: tick a band's items as they land, move a release from one
stage to the next, and add a line to the revision history.

## Releases

| Release | Code name | Stage | Holds |
|---|---|---|---|
| 0.1 | Sirius | complete, not yet tagged | The foundations: booting on aarch64 and x86_64 under QEMU, panics, kernel test suites, CI, debugging, and docs |
| 0.2 | Canopus | complete, not yet tagged | Memory and time: knowing the machine, versions, a heap, paging, interrupts, and timers |
| 0.3 | Rigil Kentaurus | complete, not yet tagged | Tasks and input |
| 0.4 | Arcturus | in development | More cores, processes, files, and programs, for graphics and the keyboard |
| 0.5 | Vega | considered | The desktop |

## 0.1, Sirius

Named after the brightest star in the night sky, for the release everything
else stands on. It proves that a kernel written in Embedded Swift can boot,
report its failures, and be tested, on two architectures, with nothing
copied from the projects that showed it could be done.

- [x] A Makefile that drives the swift.org toolchain's `swiftc`, `clang`, and
  `ld.lld`, with one folder per architecture chosen at build time.
- [x] aarch64 on QEMU's `virt` machine: boot at EL1, the PL011 UART, and
  power-off through PSCI.
- [x] x86_64 on QEMU's `q35` machine: PVH boot, the switch to long mode,
  COM1, and power-off through ACPI.
- [x] Panics for every CPU exception, with Swift runtime traps named as
  such, and the faulting address for `llvm-symbolizer`.
- [x] Kernel test suites that boot as their own kernels, a serial protocol,
  `osmium-test` to read it, and CI on both architectures.
- [x] `make debug` for lldb and VS Code, and docs for development, testing,
  and architecture.

## 0.2, Canopus

Named after the second brightest star, long used to steer spacecraft. 0.2
gives the kernel what everything after it needs: knowing the machine it's
on, memory it can hand out, and a sense of time. When it's done, the kernel
can use classes, `Array`, and `String`, and the limits on memory and
interrupts in [architecture.md](./architecture.md#current-limits) are gone.

**0.2.1xx, knowing the machine**

QEMU gives an ELF kernel on aarch64 no device tree, so the kernel didn't
know how much memory it had. Linux's `Image` format gets one.

- [x] Versions: `GitVersion.txt`, the Makefile working out the version, and
  the kernel printing it in its banner.
- [x] aarch64 boots as a Linux `Image`, so QEMU passes the device tree's
  address in `x0`, and the kernel reads its memory and UART from it.
- [x] x86_64 reads the memory map from PVH's `start_info`.
- [x] The kernel prints its memory map at boot, with a suite for each
  reader.

**0.2.2xx, the heap**

- [x] A physical page allocator over the memory map, refusing the kernel's
  own pages and anything firmware reserved.
- [x] `posix_memalign` and `free`, which Embedded Swift calls for classes,
  `Array`, and `String`, on top of it.
- [x] Suites for the allocator, and for Swift's own types using the heap.

**0.2.3xx, paging**

- [x] aarch64 turns its MMU and caches on, and drops `-mstrict-align`.
- [x] x86_64 maps memory beyond the first 1 GiB, including the APIC.
- [x] Guard pages under every stack, so an overflow faults rather than
  writing over what's below it.
- [x] IST stacks on x86_64, so a fault with a bad stack pointer is reported
  instead of ending in a triple fault.

**0.2.4xx, interrupts and time**

- [x] aarch64: the GIC and the generic timer.
- [x] x86_64: the local APIC and its timer.
- [x] Uptime and `sleep`, with suites for both, and unexpected interrupts
  reported as panics are today.

## 0.3, Rigil Kentaurus

Complete, not yet tagged. Tasks and input: threads and a scheduler, input on the serial
port, and a shell there to drive the kernel by hand. Threads are built for
the desktop that comes later, with names, exit statuses, and ending one
thread from another, so a task list and apps won't need a new interface.
[swift-os](https://github.com/asaptf/swift-os) (Apache-2.0, Embedded Swift,
on aarch64) is a reference for switching threads; as with 0.1, nothing is
copied from it.

**0.3.1xx, threads**

- [x] A thread table of fixed size, so the scheduler, which runs in
  interrupts, never allocates.
- [x] A context switch on each architecture, a start trampoline, and
  `yield`.
- [x] A stack for each thread, from a pool in the first 4 MiB, with a
  guard page under it.
- [x] Names, shown in panics, and an exit status with how the thread
  ended, which a thread can wait for with `join`. Threads nobody joins
  are detached, and give their entries and stacks back as they end.
- [x] Suites for threads, and for a thread's stack overflowing.

**0.3.2xx, scheduling**

- [x] Preemption on the 100 Hz tick, round-robin.
- [x] An idle thread that rests the core when every other thread is
  blocked.
- [x] Critical sections that turn interrupts off, around the heap and
  the console.
- [x] `sleep` blocks the thread rather than resting the core.
- [x] A bounded queue a thread can block on, which an interrupt can add
  to without allocating.
- [x] Ending another thread at once. What it allocated is leaked until
  apps have memory of their own.
- [x] Suites for preemption, sleeping across threads, the heap under
  preemption, and ending a thread.

**0.3.3xx, serial input**

- [x] Receive interrupts on the PL011 and COM1, into a queue.
- [x] `osmium-test` feeds a suite's input to QEMU's serial port once the
  kernel says it's ready.

**0.3.4xx, the shell**

- [x] A shell on the serial port, in its own thread, with line editing.
- [x] `help`, `version`, `mem`, `uptime`, `threads`, `kill`, `sleep`,
  `poweroff`, and `panic` and `fault` to set off the failure paths.
- [x] Suites that drive it through scripted input.

Left for later: a fault in a thread still panics, since every thread is
kernel code sharing one address space, until apps can be contained;
priorities, until the compositor shows whether it needs them; and marking
a thread that stops reading its events as not responding, which waits for
0.5's event queues.

## 0.4, Arcturus

In development. Graphics and the keyboard are its goal, and
everything before them is there so the kernel can carry them: more than one
core, memory the kernel protects, processes that a crash ends without
taking the system down, files, programs, and drivers as modules. It's where
Osmium takes its shape: Unix-like, with the structure of Haiku's kernel, a
modular kernel with its drivers as modules. Haiku (MIT) is the main
reference; [xv6](https://github.com/mit-pdos/xv6-riscv) (MIT) and
[SerenityOS](https://github.com/SerenityOS/serenity) (BSD-2-Clause) are
second opinions, and nothing is copied from any of them. The details of
each band are settled when it begins.

**0.4.1xx, more cores**

- [x] Starting the other cores: PSCI on aarch64, INIT and SIPI on x86_64.
- [x] Locks that work across cores, in place of critical sections that only
  turn interrupts off.
- [x] A scheduler on each core, with interrupts between cores to wake one.
- [ ] Suites run on more than one core.

**0.4.2xx, kernel memory protection**

- [ ] The kernel mapped with real page permissions: code read-only, data
  never executable.
- [ ] The kernel in its own part of the address space, leaving the rest for
  processes.
- [ ] Suites for writing to code and running data.

**0.4.3xx, processes**

- [ ] User mode, and an address space for each process.
- [ ] System calls.
- [ ] A fault in a process ends that process, not the system, and gives
  back what it held.

**0.4.4xx, files**

- [ ] A VFS layer.
- [ ] A filesystem held in memory, built into the boot image.
- [ ] `/dev`, for the devices the kernel knows.

**0.4.5xx, programs**

- [ ] Loading ELF programs from a file, each segment mapped with the
  permissions it asks for.
- [ ] The shell starts programs, and waits for them.

**0.4.6xx, modules**

- [ ] A driver model after Haiku's modules, compiled into the kernel first,
  and loaded from files later.
- [ ] The console UARTs and the timers moved onto it.

**0.4.7xx, graphics**

[Bevel OS](https://github.com/andrisgauracs/bevel-os) (MIT, C, on an
ESP32-S3) is the reference for the parts that aren't tied to its hardware.
Which display device QEMU gives each architecture is decided when the band
begins.

- [ ] A framebuffer driver, as a module.
- [ ] Drawing and fonts.
- [ ] Framebuffer dumps over the serial port, which fit the test protocol
  and let a headless QEMU be checked by eye.

**0.4.8xx, the keyboard**

- [ ] PS/2 on x86_64 and virtio-input on aarch64, as modules, typed into
  QEMU's window.
- [ ] Key injection over the serial port for the suites.

Ideas from Bevel OS that wait for 0.5: a compositor that tracks damaged
rectangles and repaints only those, and a pointer drawn over the picture
that never writes to the framebuffer.

## 0.5, Vega

Considered. The desktop: windows, a window manager, and a toolkit, after
VentureOS but in a direction of its own, to be discussed when 0.4 is done.

## Ideas

Worth doing someday, in no order, and not yet given a release.

- **RISC-V,** whose bare-metal Embedded Swift library the toolchain already
  ships (`riscv64-none-none-eabi`). Best as a short release of its own once
  0.4 lands, when there's multicore, user mode, and graphics to port.
- **Networking,** on virtio-net, with a network stack. After the desktop.
- **Memory hardening:** ASLR, and keeping the kernel from touching user
  memory by accident (SMAP on x86_64, PAN on aarch64).
- **Storage,** on virtio-blk, with a filesystem on disk.
- **Real hardware,** such as a Raspberry Pi or a PC, starting with a serial
  console.
- **UEFI boot,** beside QEMU's direct boot.
- **Your own libraries in the kernel:** whether swift-cst, or Hudini's
  UIScript reader, can build under Embedded Swift.
- **Release notes and tags** made from the roadmap, and published images.

## Risks

- Embedded Swift is still experimental. Its flags, and the runtime symbols
  it needs, can change between toolchains, so the toolchain stays pinned in
  `.swift-version` and each upgrade is a change of its own.
- Everything runs on QEMU only. The UARTs, power-off, and memory layout are
  QEMU's, and nothing has run on real hardware.
- The device tree reader has only read the trees QEMU makes. Firmware on
  real hardware writes paths, aliases, and buses it refuses today.
- The heap will be the first use of Embedded Swift's allocation hooks on
  bare metal here; a bug in the allocator lands in every class and array.
- QEMU's version differs between machines: 11.1 on macOS, 8.2 on Ubuntu
  24.04 and CI. Behaviour tested on one isn't guaranteed on the other.

## Revision history

| Date | Change | Summary |
|---|---|---|
| 2026-12-13 | minor | Threads run on every core. Each core runs threads from the one table, as decided, picking any ready thread in its turn, and has an idle thread of its own; a thread that becomes ready wakes a resting core with an interrupt between cores. Threads can be pinned to a core, and the boot thread is pinned to the first. `Threads.end(_:)` ends a thread running on another core by marking it and interrupting that core, and waits until it has ended. Each core preempts its own threads, and only the first core's ticks move `Clock`. The table and the stack pool grow to 32 threads besides the boot thread. Suites change what their threads share holding a spin lock rather than with interrupts off; the `Threads` suite pins its threads to the first core and checks threads running on several cores at once, a pinned thread, and ending a thread on another core, and new `BadPin` and `CorePanic` suites check pinning to a core that isn't running and a panic on another core. The shell's `threads` shows the core each running thread is on. |
| 2026-12-13 | minor | The other cores start: PSCI `CPU_ON` on aarch64, and INIT and two startup IPIs on x86_64, through a real-mode trampoline at `0x8000` that goes straight to 64-bit mode. Each core gets a stack and an exception stack over guard pages, and on x86_64 a TSS of its own, then starts its own timer and only counts its ticks; threads still run on the first core. A panic stops the other cores first, with an interrupt through the GIC on aarch64 and a non-maskable one on x86_64, and a core waiting for a spin lock halts once another has panicked. The `Cores` suite checks every core starts and ticks, and a new `StoppingCores` suite that stopped cores stop ticking. |
| 2026-12-13 | minor | 0.4, Arcturus, is in development, and 0.4.1xx, more cores, begins with `GitVersion.txt` at `0.4.100`: locks and a record for each core, still on one core, then starting the other cores, then threads on every core, then suites and docs. By my decision, the cores will share one thread table, as in xv6, rather than have a queue each, as in Haiku. State threads and interrupts share is now guarded by a `SpinLock`, which a core holds with interrupts disabled and which panics, as Haiku's do, when it's taken with interrupts on, taken twice, released by a core that doesn't hold it, or held too long; new `SpinLockInterruptsOn`, `SpinLockTakenTwice`, `SpinLockNotHeld`, and `SpinLockHeldTooLong` suites check each, and a `SpinLock` suite the rest. The thread table's lock is held across a switch. Each core reads its number from `TPIDR_EL1` or the GS base, and the boot finds the cores in the device tree's `/cpus` or, through a new reader, ACPI's MADT, which new `Cores` and `ACPI` suites and the `DeviceTree` suite check. QEMU now boots with `-smp 4`; only the first core runs. |
| 2026-12-13 | minor | 0.4, Arcturus, gets its plan, by my decision, and stays considered. Graphics and the keyboard remain its goal, and the bands before them make the kernel ready to carry them: more cores, kernel memory protection, processes, files, ELF programs, and drivers as modules, with Haiku as the main reference. Osmium is Unix-like, with the structure of Haiku's kernel. RISC-V, networking, ASLR, and SMAP move to Ideas, and the second core and apps as separate files come off it. |
| 2026-12-13 | minor | 0.3, Rigil Kentaurus, is complete, not yet tagged, with every band ticked. 0.4, Arcturus, stays considered while its plan is discussed, and `GitVersion.txt` stays at `0.3.400` until it begins. |
| 2026-12-13 | minor | The shell's failure paths and powering off land, completing 0.3.4xx, the shell, and with it the last of 0.3's bands. `panic` panics, and `fault` reads `Platform.memoryLimit`, which is never mapped, for a data abort or a page fault. A new protocol line, `SUITE EXPECT POWER OFF`, which `context.expectPowerOff()` writes, lets a suite end by turning the machine off: it passes when QEMU exits with no panic and no `SUITE DONE`. New `ShellPanic`, `ShellFault`, and `ShellPowerOff` suites run each. |
| 2026-12-13 | minor | The shell's everyday commands land: `uptime`, `mem`, `threads`, `kill`, and `sleep`. `threads` lists each thread's number, state, processor time, and name through a new `Threads.list()`, which copies the table with interrupts off and builds the list after, for the desktop's task list too. `kill` ends a thread by the number `threads` shows, and refuses the boot and idle threads and the shell's own. A new `ShellCommands` suite drives each, and the arguments they refuse. |
| 2026-12-13 | minor | The shell edits its line. `LineEditor` takes `\r`, `\n`, or `\r\n` as one Enter, removes a whole UTF-8 character on backspace (DEL or BS), clears the line on ctrl-U, drops escape sequences such as the arrow keys' whole, and rings the bell for a character that doesn't fit. A new `LineEditor` suite types into it directly, and a new `ShellEditing` suite drives the shell with keystrokes through `osmium-test`. History and moving the cursor wait for the desktop's terminal. |
| 2026-12-13 | minor | 0.3.4xx begins, with `GitVersion.txt` at `0.3.400`: the shell's scaffolding, then line editing, then the everyday commands, then the failure paths and powering off. The real kernel now ends its boot by starting a shell on the serial port, in its own thread, with `help`, `version`, and `poweroff`. The shell runs on a `Terminal`, a small protocol a screen and keyboard can implement later, and its commands are a table, as in Haiku's kernel debugger. A new `Shell` suite drives it through `osmium-test`. CI's boot now sends the shell `version` and `poweroff`. COM1 no longer has its FIFO turned on, which cleared a byte typed during boot. |
| 2026-12-13 | minor | The serial port receives, completing 0.3.3xx, serial input. `Platform.startSerialInput()` turns on the PL011's receive and receive-timeout interrupts, and COM1's received-data interrupt, and each handler hands every byte waiting to `Console.received(_:)`, which `Console.read()` takes from. A new `SerialInput` suite reads a line `osmium-test` sends, and checks that what the queue can't hold is dropped and counted while the rest stays in order. It passes under QEMU 11.1 on macOS and 8.2 on Ubuntu. |
| 2026-12-13 | minor | Device interrupts are routed. aarch64 reads the console's interrupt from the device tree (`<0 1 4>` on `virt`, GIC ID 33) and the GIC sends it to this core with its trigger; x86_64 maps the I/O APIC at q35's `0xFEC00000`, checks its version register, and sends COM1's ISA line 4 to vector 80. A device interrupt the controller doesn't have panics with `Can't route a device's interrupt.`, which a new `BadInterruptRoute` suite checks, and a new `InterruptRouting` suite checks the routing as the controllers hold it. The `DeviceTree` suite gains a fixture, `interrupts.dts`, for consoles whose interrupts it refuses. By my decision, a suite's `input` file uses Unix line endings. |
| 2026-12-13 | minor | `osmium-test` sends a suite its input. A suite with an `input` file in its folder calls `context.askForInput()`, which writes the new protocol line `SUITE WAITING FOR INPUT`; the runner, given the file with `--input`, reads QEMU's output as it arrives and sends the file, as is, to QEMU's standard input, and so the serial port, once that line comes. A suite fails if it asks without input, asks twice, or has input it never asks for. New host tests cover the cue and the parser, and a `TestRunnerTests` target runs the runner against bash scripts standing in for QEMU. Checked by hand under QEMU 11.1 on macOS and 8.2 on Ubuntu, with a suite that asked for input. |
| 2026-12-13 | minor | 0.3.3xx begins, with `GitVersion.txt` at `0.3.300`: the console's input queue, then `osmium-test` feeding input, then routing device interrupts, with x86_64's I/O APIC, then receiving on the PL011 and COM1. The console now keeps received bytes in a 256-byte `BoundedQueue`, made at boot, which `Console.read()` takes from and `Console.received(_:)` adds to, counting what it drops; a new `ConsoleInput` suite checks it from the test interrupt. By my decision, 0.4's ideas are marked as points to discuss when it's planned. |
| 2026-12-13 | minor | Ending a thread lands, completing 0.3.2xx, scheduling. `Threads.end(_:)` ends another thread at once, ready or blocked in a sleep, a join, or a queue, records `ThreadEnd.ended`, and wakes anything joining it; it refuses the boot thread and the idle thread with `ThreadError.notEndable`, and the caller with `endingItself`, and leaves a thread that has already ended as it is. What the ended thread allocated is leaked until apps have memory of their own. A new `Ending` suite checks ending busy, sleeping, joining, queue-blocked, detached, and unstarted threads, and the refusals. |
| 2026-12-13 | minor | A bounded queue lands. `BoundedQueue<capacity, Element>` keeps its items in place, so `add` never blocks or allocates and an interrupt handler can use it, returning false when the queue is full; `take` blocks the thread, waiting for `WaitReason.item`, until there's an item. Test kernels gain an interrupt a suite can send itself, and the heap counts its allocations. A new `BoundedQueue` suite checks the order, a full queue, blocking, several takers, and adds from that interrupt without allocating. |
| 2026-12-13 | minor | The timer preempts threads. Each gets a time slice from the policy, one tick with `RoundRobin`, and the timer's handler switches threads last, after its end of interrupt. The heap, the console, and the thread table's readers run in critical sections, and a panic disables interrupts first. A new `Preemption` suite checks that spinning threads share the core fairly, that sleepers wake on time, that registers survive, and that the heap stays intact under three allocating threads, which it doesn't without its critical sections. The `Threads` suite stops the timer, since it checks the switches threads ask for. |
| 2026-12-13 | minor | Threads block. `Clock.sleep` blocks the running thread until its tick, which the timer's interrupt wakes, and `join` blocks until the thread ends, woken by its ending or by its being detached. The idle thread runs when every other thread is blocked, waiting with interrupts disabled so no wakeup is missed. Each tick is counted against the thread that was running, which `Threads.ticksRun(of:)` reports. A new `Blocking` suite checks them, and passed five runs in a row on both architectures. |
| 2026-12-13 | minor | 0.3.2xx begins, with `GitVersion.txt` at `0.3.200`: the scaffolding for scheduling, then blocking, then preemption, then the bounded queue, then ending a thread. Which thread runs next, and for how long, is now a `SchedulingPolicy`, picked when the kernel is built as Haiku's scheduler modes are picked at run time, with `RoundRobin` built in. `withInterruptsDisabled` makes critical sections, a blocked thread will record what it waits for in its own entry, as Unix's sleep and wakeup do, and the idle thread starts at boot, in entry 1. The last thread that could run ending now panics with `No thread is left to run.`, in the `NoReadyThread` suite renamed `NoThreadLeft`, and a new `SchedulingPolicy` suite checks the policy and critical sections. |
| 2026-12-13 | minor | By my decision, the idle thread moves from 0.3.1xx to 0.3.2xx, where blocking first makes it needed: while switching is cooperative the boot thread is always ready, and detached threads free their own entries. That completes 0.3.1xx, threads. |
| 2026-12-13 | minor | Threads have names, exit statuses, `join`, and `detach`. `Threads.start(name:_:)` returns a `ThreadID` that carries its entry's generation, so a stale ID never names a newer thread, and throws `ThreadError.tableFull` rather than returning nil. A detached thread gives its entry back as it ends, so nothing has to collect finished threads, and every panic ends by naming the thread that was running. The `Threads` suite grows to 18 tests, and a new `ThreadStackOverflow` suite checks a thread running out of stack. The idle thread is still to come, so 0.3.1xx isn't complete. |
| 2026-12-13 | minor | Threads switch, cooperatively, on both architectures. `Threads.start(_:)` runs a closure on a stack from the pool, and `Threads.yield()` runs the next ready thread, through `arch_switch_threads`, which keeps the registers a function must keep, d8 to d15 and FPCR on aarch64 and MXCSR and the x87 control word on x86_64 included, in a frame on the thread's stack. The thread table moves to static storage, so the boot allocates nothing for it. The `Threads` suite checks threads take turns and that registers survive a switch, and a new `NoReadyThread` suite checks the panic when the last ready thread ends. The idle thread moves to the next step, with freeing finished threads. |
| 2026-12-13 | minor | 0.3, Rigil Kentaurus, is in development, and 0.3.1xx begins, with `GitVersion.txt` at `0.3.100`: the stack pool and the thread table, then switching threads, then names, `join`, and exit statuses. Each `linker.ld` lays out 16 thread stacks of 32 KiB, each over a guard page `Boot.S` leaves unmapped, and a stack overflow now says which stack ran out, which a new `ThreadStackGuard` suite checks for the pool. The boot thread is entry 0 of a fixed table, which a new `Threads` suite checks. |
| 2026-12-13 | minor | 0.3, Rigil Kentaurus, gets its plan, by my decision, and stays considered: threads built for the coming desktop (names, `join` and exit statuses, ending a thread), preemptive scheduling with a blocking queue, input on the serial port, and a serial shell. The real keyboard moves to 0.4, Arcturus, beside the framebuffer. |
| 2026-12-13 | minor | Uptime and `sleep` land, completing 0.2.4xx and with it 0.2, Canopus, now complete, not yet tagged. `Clock.uptime` counts milliseconds in 10 ms ticks, and `Clock.sleep(milliseconds:)` rests the core between ticks for at least the time asked. A new `Time` suite checks both, and the tick rate, against the generic timer's count or the PIT. |
| 2026-12-13 | minor | Timers tick at 100 Hz on both architectures: aarch64's generic virtual timer, and x86_64's local APIC timer, measured against the PIT at boot. A timer that never ticks panics with `The timer isn't ticking.`, which a new `StoppedTimer` suite checks, and a new `Timer` suite checks that interrupts keep every register, with test kernels overwriting the ones a function may change on every interrupt. |
| 2026-12-13 | minor | 0.2.4xx begins, with `GitVersion.txt` at `0.2.400`: interrupt controllers and returning from an interrupt, then timer ticks at 100 Hz, then uptime and `sleep`. Interrupts are now on during boot and in every suite: aarch64 reads its GICv2 from the device tree, x86_64 masks the legacy PICs and turns on its local APIC, and an unexpected interrupt panics, which a new `UnexpectedInterrupt` suite checks. |
| 2026-12-12 | minor | Guard pages land, completing 0.2.3xx: each `Boot.S` maps the kernel's first 4 MiB in 4 KiB pages and leaves a guard page under the stack and the exception stack unmapped, so an overflow panics with `Stack overflow.`, which a new `StackOverflow` suite checks. |
| 2026-12-12 | minor | x86_64 gives every exception its own stack through the TSS's interrupt stack table, so a fault with a bad stack pointer is reported instead of ending in a triple fault. A new `BadStack` suite checks it on both architectures. |
| 2026-12-12 | minor | Both architectures map all the RAM the boot loader reports, beyond the boot map, in 2 MiB pages or 1 GiB blocks, from a fixed pool of page tables: up to 16 GiB on x86_64 and 512 GiB on aarch64. x86_64 maps its local APIC uncached. A suite can boot with its own QEMU flags. |
| 2026-12-12 | minor | 0.2.3xx begins, with `GitVersion.txt` at `0.2.300`: map all RAM from the memory map on both architectures, with the page tables in a fixed pool, then IST stacks on x86_64, then guard pages. aarch64 now turns its MMU and caches on in `Boot.S`, mapping its devices and the first 1 GiB of RAM, and drops `-mstrict-align`, which retires the risk of exclusive loads and stores on Device memory. |
| 2026-12-12 | minor | The heap lands: `posix_memalign` and `free` with blocks of 16 to 1024 bytes and whole pages beyond, the Unicode tables for `String`, and a fixed hash seed. The kernel can use classes, `Array`, `String`, and `Dictionary`. 0.2.2xx, the heap, is complete. |
| 2026-12-12 | minor | The page allocator lands: runs of whole pages from the usable memory, one byte of state per page, and a panic for freeing what isn't allocated. |
| 2026-12-12 | minor | 0.2.2xx begins, with `GitVersion.txt` at `0.2.200`: a page allocator, then `posix_memalign` and `free` with blocks of power-of-two sizes, a fixed hash seed for `Dictionary` and `Set`, and the aarch64 atomics risk accepted until paging. Both readers now report reserved memory, and the kernel prints the whole pages it could hand out. |
| 2026-12-12 | minor | x86_64 reads its RAM from the memory map in PVH's `start_info`, and both architectures print their memory map at boot. 0.2.1xx, knowing the machine, is complete. |
| 2026-12-12 | minor | aarch64 boots as a Linux `Image`, and reads its memory and console UART from the device tree QEMU passes in `x0`. kmain now takes what the boot loader passed on both architectures, and aarch64 prints its memory at boot. |
| 2026-12-12 | minor | 0.2.1xx begins, with `GitVersion.txt` at `0.2.100`. Versions land: `tools/version.sh` follows the GitVersion plugin's rules, with CityLimits' `GitVersion.env`, and the kernel prints its version at boot. |
| 2026-12-12 | major | The roadmap starts, by my decision: releases named after the brightest stars, versions worked out by the Makefile from `GitVersion.txt`, and no scorecard for now. The foundations are 0.1, Sirius, complete. 0.2, Canopus, memory and time, is in development. The desktop's direction waits for 0.5. |
