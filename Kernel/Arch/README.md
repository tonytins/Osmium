# Architectures

Each folder here is one architecture. The Makefile builds the one named by
`ARCH` (`make ARCH=aarch64`), compiling its Swift files into the same
module as `Kernel/Core/`. There's no protocol and no runtime dispatch:
choosing the folder is the choice of architecture.

## What a folder provides

- `arch.mk`: `SWIFT_TARGET`, `CLANG_TARGET`, any `ARCH_SWIFTFLAGS` and
  `ARCH_CFLAGS`, and the `QEMU` command and `QEMU_FLAGS` for `make run`.
- `linker.ld`: the memory layout. It defines `__kernel_start`,
  `__kernel_end`, `__bss_start`, `__bss_end`, and `__stack_top`.
- `Boot.S`: `_start`, which sets up the stack, zeroes `.bss`, and calls
  `kmain` on the first core only. It also holds any routine that needs
  special instructions, declared for Swift in `Kernel/Bridge.h`.
- `Platform.swift`: an `enum Platform` with these members, which
  `Kernel/Core/` calls:

  | Member | Does |
  | --- | --- |
  | `static let architecture: StaticString` | Name shown at boot, such as `aarch64` |
  | `static let machine: StaticString` | Machine shown at boot, such as `QEMU virt` |
  | `static func checkBootState()` | Panics if the CPU isn't in the state the kernel expects |
  | `static func write(_ byte: UInt8)` | Writes one byte to the serial port |
  | `static func powerOff() -> Never` | Turns the machine off |
  | `static func halt() -> Never` | Stops the current core for good |

If a folder is missing a member, the build fails with an error naming it.
