# Architectures

Each folder here is one architecture. The Makefile builds the one named by
`ARCH` (`make ARCH=aarch64`), compiling its Swift files into the same
module as `Kernel/Core/`. There's no protocol and no runtime dispatch:
choosing the folder is the choice of architecture.

## What a folder provides

- `arch.mk`: `SWIFT_TARGET`, `CLANG_TARGET`, any `ARCH_SWIFTFLAGS` and
  `ARCH_CFLAGS`, the `QEMU` command and `QEMU_FLAGS` for `make run`, with
  `-smp 4`, which the `Cores` suite expects, and
  `QEMU_TEST_FLAGS`, which `make test` adds so `exitQEMU` works. Set
  `BOOT_IMAGE_FORMAT := binary` to boot a flat copy of the ELF, made with
  `llvm-objcopy`, instead of the ELF itself, as aarch64 does for its Linux
  `Image`.
- `linker.ld`: the memory layout. It defines `__kernel_start`,
  `__kernel_end`, `__bss_start`, `__bss_end`, `__stack_top`,
  `__exception_stack_top`, and `__stack_guard` and
  `__exception_stack_guard`, the 4 KiB guard page under each stack. It
  also lays out the thread stack pool, `__thread_stacks` to
  `__thread_stacks_end`, in slots of `THREAD_STACK_SLOT` bytes, each a
  4 KiB guard page with a stack above it, and defines
  `THREAD_STACK_COUNT`, which must match `Threads.capacity` less one,
  and the core stacks, `__core_stacks` to `__core_stacks_end`, seven
  slots of `CORE_STACK_SLOT` bytes, one for each core after the first:
  a guard page, the core's stack, another guard page, and
  `CORE_EXCEPTION_STACK` bytes of exception stack. aarch64's also defines
  `__kernel_size` for its Image header.
- `Boot.S`: `_start`, which sets up the stack, sets the register
  `arch_core_number` reads to give 0, zeroes `.bss`, maps
  `Platform.mappedMemory` one to one, except the guard pages under the
  two stacks and at the start of each thread stack slot, which it leaves
  unmapped, installs the exception handlers, and
  calls `kmain` on the first core only, with the address of whatever the
  boot loader passed, or 0 if it passed nothing. Each core after the
  first starts where `Platform.startCore` sends it, gets its number, the
  register `arch_core_number` reads, its stacks, and its exception
  handlers, turns on the boot map, and calls `core_main` with its number,
  on its stack from the core stacks, leaving both guard pages in its slot
  unmapped. It sends every
  interrupt to `arch_interrupt`, on the interrupted code's stack, saving
  and restoring every register a Swift function may change, SIMD
  registers included, and returning to the interrupted code. Each
  exception handler runs on its core's exception stack without touching the stack that faulted, so a bad stack
  pointer is still reported, and calls `arch_exception`. Test kernels call
  `fault_on_stack`, which moves the stack pointer to the given address and
  writes to the stack, for the `BadStack` suite, and also
  `scramble_caller_saved_registers` and `registers_survive_interrupts`,
  for the `Timer` suite, and `registers_survive_switch`, for the
  `Threads` suite. For threads it provides `arch_switch_threads`, which
  saves every register a function must keep, the floating-point mode
  bits included, in a frame on the current stack, stores the stack
  pointer, and returns into the thread whose frame is at the next one;
  `arch_prepare_thread_stack`, which builds that frame for a thread that
  hasn't run; and `thread_start`, where such a thread's first switch
  returns to, which calls `thread_entry`. It also defines
  `boot_page_table`, the table `mapRAM` adds to, and `page_table_pool` to
  `page_table_pool_end`, zeroed 4 KiB tables for it, and
  `arch_page_tables_changed`, which makes added entries take effect.
  Boot.S also holds any routine that needs special instructions, declared
  for Swift in `Kernel/Bridge.h`.
- `Exceptions.swift`: `arch_exception`, exported with `@_cdecl`. It takes
  whatever registers describe the exception on that architecture and calls
  `panic` with a description and the faulting address. A Swift runtime
  trap should say so, since it's the most common cause.
- `Interrupts.swift`: `arch_interrupt`, exported with `@_cdecl`, which
  returns for a spurious interrupt, and for the timer's counts the tick
  for its core with `core_count_tick`, calls `Clock.tick()` on core 0
  only, then `Threads.tick()`, then, after its end of interrupt,
  `Threads.preemptIfDue()`, which may switch threads. For the wake
  interrupt, `wakeCore(_:)` sends, it ends the interrupt and calls
  `Threads.preemptIfDue()`. It halts for the
  interrupt `stopOtherCores()` sends, once `Cores.isStopping` is set, and
  panics with `Unexpected interrupt` for any other, and the interrupt
  controller's setup, in an extension of `Platform`. In test kernels it
  calls `scramble_caller_saved_registers` first.
- `Timer.swift`: the timer, and its members of `Platform`.
- `Platform.swift`: an `enum Platform` with these members, which
  `Kernel/Core/` calls:

  | Member | Does |
  | --- | --- |
  | `static let architecture: StaticString` | Name shown at boot, such as `aarch64` |
  | `static let machine: StaticString` | Machine shown at boot, such as `QEMU virt` |
  | `static let mappedMemory: Range<UInt>` | What `Boot.S` maps one to one, which the boot loader's data must be inside. Its end must be on a 2 MiB boundary |
  | `static let memoryLimit: UInt` | RAM at or above this isn't mapped |
  | `static func mapRAM(_ range: MemoryRange) -> UInt` | Maps `range`, in whole 2 MiB pages above `mappedMemory`, one to one as cached memory, with tables from `pageTablePool`. Returns where it stopped, which is before `range.end` only if the pool ran out |
  | `static func start(bootArgument: UInt) -> BootMemory` | Panics if the CPU isn't in the state the kernel expects, reads what the boot loader passed, records the cores the firmware lists with `Cores.record(_:)`, the one booted on first, and returns the RAM it reported and what's reserved in it, including the boot loader's own data |
  | `static func write(_ byte: UInt8)` | Writes one byte to the serial port |
  | `static func startSerialInput()` | Turns on the serial port's receive interrupt, whose handler gives each byte to `Console.received(_:)`, and takes any bytes already waiting. Called once, after `startInterrupts()` and `Console.prepareInput()` |
  | `static func powerOff() -> Never` | Turns the machine off |
  | `static func halt() -> Never` | Stops the current core for good |
  | `static func startInterrupts()` | Sets up the interrupt controller, routes the console UART's interrupt to this core, and enables interrupts. Called once, after the page allocator is set up |
  | `static func waitForInterrupt()` | Waits until an interrupt arrives (`wfi`, `hlt`) |
  | `static func startTimer(ticksPerSecond: UInt)` | Starts a timer whose interrupt calls `Clock.tick()` that often, then calls `waitForTick()`. Called once, after `startInterrupts()` |
  | `static func startCore(_ number: Int) -> Bool` | Asks for core `number` to start, at the entry in `Boot.S` that calls `core_main`. Returns false if it can't be asked; the core may still not start. Called by `Cores.startOthers()`, from a thread, which may sleep |
  | `static func startCoreInterrupts()` | Sets up this core's side of the interrupt controller, on a core after the first |
  | `static func startCoreTimer()` | Starts this core's timer at the rate `startTimer` set, on a core after the first |
  | `static func wakeCore(_ number: Int)` | Sends core `number` the wake interrupt, which ends its idle thread's rest. Must not allocate or take a lock |
  | `static func stopOtherCores()` | Sends every other running core, and no core that wasn't started, an interrupt that halts it once `Cores.isStopping` is set; one that reaches a core with interrupts disabled where the platform has one. Must not allocate or take a lock |
  | `static func waitForTick()` | Waits for the next tick, and calls `timerIsntTicking()` if none comes within about ten ticks' time, measured without interrupts |
  | `static func exitQEMU(status: UInt8) -> Never` | Stops QEMU with an exit status; test kernels only |
  | `static func interruptSelf()` | Sends this core an interrupt that nothing handles; test kernels only |
  | `static func sendTestInterrupt()` | Sends this core the interrupt whose handler runs `TestInterrupt.handler`, which `arch_interrupt` ends with an EOI; test kernels only |
  | `static func stopTimer()` | Stops the timer interrupting; test kernels only |

`Kernel/Bridge.h` gives each architecture `arch_core_number` and
`arch_set_core_number`, which keep the core's number in a register only
the kernel uses, `arch_core_hardware_id`, the ID the firmware lists the
core by, and `arch_spin_hint`, which a core runs while it waits for a
spin lock. `Kernel/Runtime/Cores.c` holds `core_hardware_ids`, each
core's hardware ID by number, and `core_ticks`, each core's timer ticks.

If a folder is missing a member, the build fails with an error naming it.
