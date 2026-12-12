# Architectures

Each folder here is one architecture. The Makefile builds the one named by
`ARCH` (`make ARCH=aarch64`), compiling its Swift files into the same
module as `Kernel/Core/`. There's no protocol and no runtime dispatch:
choosing the folder is the choice of architecture.

## What a folder provides

- `arch.mk`: `SWIFT_TARGET`, `CLANG_TARGET`, any `ARCH_SWIFTFLAGS` and
  `ARCH_CFLAGS`, the `QEMU` command and `QEMU_FLAGS` for `make run`, and
  `QEMU_TEST_FLAGS`, which `make test` adds so `exitQEMU` works. Set
  `BOOT_IMAGE_FORMAT := binary` to boot a flat copy of the ELF, made with
  `llvm-objcopy`, instead of the ELF itself, as aarch64 does for its Linux
  `Image`.
- `linker.ld`: the memory layout. It defines `__kernel_start`,
  `__kernel_end`, `__bss_start`, `__bss_end`, `__stack_top`, and
  `__exception_stack_top`. aarch64's also defines `__kernel_size` for its
  Image header.
- `Boot.S`: `_start`, which sets up the stack, zeroes `.bss`, installs
  the exception handlers, and calls `kmain` on the first core only, with
  the address of whatever the boot loader passed, or 0 if it passed
  nothing. Each
  handler moves to the exception stack and calls `arch_exception`. Boot.S
  also holds any routine that needs special instructions, declared for
  Swift in `Kernel/Bridge.h`.
- `Exceptions.swift`: `arch_exception`, exported with `@_cdecl`. It takes
  whatever registers describe the exception on that architecture and calls
  `panic` with a description and the faulting address. A Swift runtime
  trap should say so, since it's the most common cause.
- `Platform.swift`: an `enum Platform` with these members, which
  `Kernel/Core/` calls:

  | Member | Does |
  | --- | --- |
  | `static let architecture: StaticString` | Name shown at boot, such as `aarch64` |
  | `static let machine: StaticString` | Machine shown at boot, such as `QEMU virt` |
  | `static let mappedMemory: Range<UInt>` | The RAM the kernel maps, which it can reach without faulting; RAM outside it isn't used |
  | `static func start(bootArgument: UInt) -> BootMemory` | Panics if the CPU isn't in the state the kernel expects, reads what the boot loader passed, and returns the RAM it reported and what's reserved in it, including the boot loader's own data |
  | `static func write(_ byte: UInt8)` | Writes one byte to the serial port |
  | `static func powerOff() -> Never` | Turns the machine off |
  | `static func halt() -> Never` | Stops the current core for good |
  | `static func exitQEMU(status: UInt8) -> Never` | Stops QEMU with an exit status; test kernels only |

If a folder is missing a member, the build fails with an error naming it.
