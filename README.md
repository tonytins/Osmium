# Osmium

Osmium (working title) is a hobby operating system written in
[Embedded Swift](https://www.swift.org/get-started/embedded/), running on bare
metal for 64-bit ARM (`aarch64`) and x86 (`x86_64`) under QEMU. It replaces
[VentureOS](https://github.com/tonytins/VentureOS).

## Status

Very early. The kernel boots on both architectures under QEMU, prints a
banner on the serial port, and powers off. A CPU exception, including a
Swift runtime trap such as a failed `precondition`, prints a kernel panic
with the faulting address. Kernel test suites boot in QEMU and report their
results, and CI runs them on every push and pull request.

### Current limits

- No heap, so no classes, `Array`, or `String` in the kernel yet.
- No memory management. aarch64 runs with the MMU off, and x86_64 maps only
  the first 1 GiB, one to one.
- No interrupts, timers, or second core.
- QEMU only: the serial ports, power-off, and memory layout are QEMU's
  `virt` (aarch64) and `q35` (x86_64) machines. Nothing has run on real
  hardware.
- On x86_64, a fault with a bad stack pointer is a triple fault, which QEMU
  ends without a message, until the kernel has IST stacks.

## Quick start

You need a [swift.org](https://www.swift.org/install/) toolchain (Swift 6.4.3,
not Xcode's), QEMU, and GNU Make. macOS and Linux both work.

```sh
make run                   # build and boot on aarch64; the serial port is your terminal
make run ARCH=x86_64
make test                  # boot every kernel test suite and report
make test ARCH=x86_64
swift test                 # host tool tests
```

```
Osmium booting on aarch64 (QEMU virt)
Kernel image 0x0000000040080000 to 0x0000000040095940 (87 KiB)
Nothing left to do. Powering off.
```

`make test` runs each suite in `Kernel/Tests` as its own kernel:

```
PASS Faults: panicked as expected (Data abort)
PASS Formatting: 5 of 5 tests passed
PASS Runtime: 5 of 5 tests passed
PASS Traps: panicked as expected (Swift runtime trap)
```

`SUITES=Formatting` runs some of them, and
`TEST_RUNNER_FLAGS="--format json"` prints one JSON object per suite.

### Reading a panic

```
KERNEL PANIC: Swift runtime trap: a precondition, overflow, or bounds check failed
  at 0x0000000040081590
  ESR_EL1 0x00000000f2000001
```

`llvm-symbolizer`, from the same toolchain, turns the address after `at`
into a source line, given the kernel that panicked:

```sh
llvm-symbolizer --obj=build/aarch64/osmium.elf <address>
```

## Layout

- `Kernel/Core/`: portable Swift shared by every kernel.
- `Kernel/Arch/<arch>/`: boot code, memory layout, and hardware access for
  one architecture. [Kernel/Arch/README.md](Kernel/Arch/README.md) lists
  what each one provides.
- `Kernel/Main/`: the kernel's entry point.
- `Kernel/Testing/` and `Kernel/Tests/`: the test harness and the suites.
- `Kernel/Runtime/` and `Kernel/Bridge.h`: the C and assembly Swift needs.
- `Sources/` and `Tests/`: `osmium-test`, the host tool that runs a suite
  in QEMU, and its tests.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) and [AGENTS.md](AGENTS.md).

## Credits

The QEMU test pipeline follows the one in [Cosmos](https://github.com/CosmosOS/Cosmos).
The boot approach was informed by [swift-os](https://github.com/asaptf/swift-os).
No code was copied from either.

## License

[BSD 3-Clause](LICENSE).
