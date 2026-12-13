# Osmium

Osmium (working title) is a hobby operating system written in
[Embedded Swift](https://www.swift.org/get-started/embedded/), running on bare
metal for 64-bit ARM (`aarch64`) and x86 (`x86_64`) under QEMU. It replaces
[VentureOS](https://github.com/tonytins/VentureOS).

## Status

Very early. The kernel boots on both architectures under QEMU, prints a
banner on the serial port, and starts a shell there, with `help`,
`version`, `uptime`, `mem`, `threads`, `kill`, `sleep`, `poweroff`, and
`panic` and `fault` to try the failure paths. A CPU exception, including a
Swift runtime trap such as a failed `precondition`, prints a kernel panic
with the faulting address. Kernel test suites boot in QEMU and report their
results, and CI runs them on every push and pull request.

The kernel maps all its RAM and has a heap, so it can use classes, `Array`,
and `String`. Interrupts are on, a timer ticks 100 times a second for its
uptime and `sleep`, what arrives on the serial port is kept for a
thread to read, and an unexpected interrupt panics. Threads run on
every core. See
[Current limits](docs/architecture.md#current-limits), and the
[roadmap](docs/ROADMAP.md) for what's next.

## Quick start

You need a [swift.org](https://www.swift.org/install/) toolchain (Swift 6.4.3,
not Xcode's), QEMU, and GNU Make. macOS and Linux both work.

```sh
make run                   # build and boot on aarch64; the serial port is your terminal
make run ARCH=x86_64
make test                  # boot every kernel test suite and report
make test ARCH=x86_64
make debug                 # boot paused, waiting for lldb on port 1234
swift test                 # host tool tests
```

```
Osmium 0.4.103+main.f074f730dbd5 booting on aarch64 (QEMU virt)
Cores 4, booted on hardware ID 0
Kernel image 0x0000000040080000 to 0x0000000040218000 (1632 KiB)
Memory 0x0000000040000000 to 0x0000000048000000 (128 MiB)
Reserved 0x0000000044000000 to 0x0000000044100000 (1 MiB): device tree
Usable 0x0000000040000000 to 0x0000000040080000 (512 KiB)
Usable 0x0000000040218000 to 0x0000000044000000 (63392 KiB)
Usable 0x0000000044100000 to 0x0000000048000000 (63 MiB)
Pages 32095 free (128380 KiB), 9 holding the page allocator's records
Thread stacks 32 of 32 KiB, each over a guard page
Timer ticking at 100 Hz
Cores 4 running
Type help for a list of commands.
osmium> version
Osmium 0.4.103+main.f074f730dbd5 on aarch64 (QEMU virt)
osmium> poweroff
Powering off.
```

`make test` runs each suite in `Kernel/Tests` as its own kernel:

```
PASS ACPI: 8 of 8 tests passed
PASS BadDeviceTree: panicked as expected (Can't read the device tree.)
PASS BadHeapFree: panicked as expected (Can't free this heap memory.)
PASS BadInterruptRoute: panicked as expected (Can't route a device's interrupt.)
PASS BadPageFree: panicked as expected (Can't free these pages.)
PASS BadPin: panicked as expected (A thread was pinned to a core that isn't running.)
PASS BadStack: panicked as expected (Data abort)
PASS BadStartInfo: panicked as expected (Can't read PVH's start_info.)
PASS Blocking: 7 of 7 tests passed
PASS BootMemory: 9 of 9 tests passed
PASS BoundedQueue: 8 of 8 tests passed
PASS ConsoleInput: 4 of 4 tests passed
PASS CorePanic: panicked as expected (Panicked on another core.)
PASS Cores: 9 of 9 tests passed
PASS DeviceTree: 37 of 37 tests passed
PASS Ending: 9 of 9 tests passed
PASS Faults: panicked as expected (Data abort)
PASS Formatting: 5 of 5 tests passed
PASS FragmentedMemory: panicked as expected (The usable memory splits into more than 16 ranges.)
PASS Heap: 9 of 9 tests passed
PASS InterruptRouting: 4 of 4 tests passed
PASS LineEditor: 9 of 9 tests passed
PASS NoThreadLeft: panicked as expected (No thread is left to run.)
PASS OutOfMemory: panicked as expected (Out of memory.)
PASS PageAllocator: 10 of 10 tests passed
PASS Paging: 10 of 10 tests passed
PASS Preemption: 5 of 5 tests passed
PASS Runtime: 5 of 5 tests passed
PASS SchedulingPolicy: 7 of 7 tests passed
PASS SerialInput: 3 of 3 tests passed
PASS Shell: 5 of 5 tests passed
PASS ShellCommands: 8 of 8 tests passed
PASS ShellEditing: 3 of 3 tests passed
PASS ShellFault: panicked as expected (Data abort)
PASS ShellPanic: panicked as expected (Panic requested from the shell.)
PASS ShellPowerOff: powered off as expected
PASS SpinLock: 5 of 5 tests passed
PASS SpinLockHeldTooLong: panicked as expected (A spin lock was held too long.)
PASS SpinLockInterruptsOn: panicked as expected (A spin lock was taken with interrupts on.)
PASS SpinLockNotHeld: panicked as expected (A core released a spin lock it doesn't hold.)
PASS SpinLockTakenTwice: panicked as expected (A core took a spin lock it already holds.)
PASS StackOverflow: panicked as expected (Stack overflow.)
PASS StartInfo: 13 of 13 tests passed
PASS StoppedTimer: panicked as expected (The timer isn't ticking.)
PASS StoppingCores: 1 of 1 tests passed
PASS SwiftTypes: 4 of 4 tests passed
PASS ThreadStackGuard: panicked as expected (Stack overflow.)
PASS ThreadStackOverflow: panicked as expected (Stack overflow.)
PASS Threads: 23 of 23 tests passed
PASS Time: 5 of 5 tests passed
PASS Timer: 2 of 2 tests passed
PASS Traps: panicked as expected (Swift runtime trap)
PASS UnexpectedInterrupt: panicked as expected (Unexpected interrupt)
```

`SUITES=Formatting` runs some of them, and
`TEST_RUNNER_FLAGS="--format json"` prints one JSON object per suite.

## Documentation

- [Development](docs/development.md): setup, building, running, debugging
  in lldb or VS Code, and reading a panic.
- [Testing](docs/testing.md): kernel test suites, the test runner, the
  serial protocol, and CI.
- [Architecture](docs/architecture.md): how the kernel boots on each
  architecture, how the code is laid out, and what's missing.
- [Roadmap](docs/ROADMAP.md): how Osmium releases, the release in
  development, the ones considered, ideas, and risks.
- [Kernel/Arch/README.md](Kernel/Arch/README.md): what an architecture
  provides.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Reviews follow [REVIEW.md](REVIEW.md).

## Credits

The QEMU test pipeline follows the one in [Cosmos](https://github.com/CosmosOS/Cosmos).
The boot approach was informed by [swift-os](https://github.com/asaptf/swift-os).
No code was copied from either.

## License

[BSD 3-Clause](LICENSE).
