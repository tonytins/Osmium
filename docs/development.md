# Development

How to set up, build, run, and debug Osmium. Testing has its own page,
[testing.md](testing.md), and how the kernel works is in
[architecture.md](architecture.md).

## Setup

You need three things, on macOS or Linux:

- **A swift.org toolchain, Swift 6.4.3.** Xcode's toolchain won't do: only
  the swift.org one ships the Embedded Swift library for bare-metal targets,
  and the `clang` and `ld.lld` that match it. With
  [swiftly](https://www.swift.org/install/), run `swiftly install 6.4.3`;
  the repository's `.swift-version` makes swiftly pick it inside the
  checkout.
- **QEMU**, for both architectures. On macOS, `brew install qemu`. On
  Debian or Ubuntu, `apt install qemu-system-arm qemu-system-x86`.
- **GNU Make.**

The Makefile finds `clang` and `ld.lld` next to the `swiftc` on your `PATH`.
If that's the wrong toolchain, it stops with an error that says what's
missing:

```
error: .../XcodeDefault.xctoolchain/usr/bin/ld.lld not found. The kernel needs a swift.org toolchain, which includes ld.lld.
```

## Building

```sh
make                       # build/aarch64/osmium.elf, and osmium.bin, which QEMU boots
make ARCH=x86_64           # build/x86_64/osmium.elf, which QEMU boots
make clean                 # remove build/
make version               # print the version the build will use
```

`ARCH` picks a folder under `Kernel/Arch/`; an unknown one lists the
supported ones. The build has no warnings, and C warnings are errors.

These variables change the build. Pass them on the command line, as in
`make ARCH=x86_64`.

| Variable | Default | Does |
| --- | --- | --- |
| `ARCH` | `aarch64` | Architecture to build and boot |
| `BUILD_ROOT` | `build` | Where build output goes, such as a container's own disk |
| `SWIFTC` | `swiftc` | Swift compiler; `clang` and `ld.lld` are found beside it |
| `TOOLCHAIN_BIN` | from `SWIFTC` | Folder holding `clang` and `ld.lld`, to override the lookup |
| `SWIFT` | `swift` | SwiftPM, for building `osmium-test` |
| `SUITES` | every suite | Test suites `make test` runs |
| `TEST_TIMEOUT` | `60` | Seconds before `osmium-test` stops a suite |
| `TEST_RUNNER_FLAGS` | none | Extra options for `osmium-test`, such as `--format json` |
| `DEBUG_PORT` | `1234` | Port for `make debug`'s GDB server |

## Versions

Every build of the kernel knows its version and prints it in its banner.
`tools/version.sh` works it out the way the
[GitVersion](https://github.com/tonytins/GitVersion) plugin does for
SwiftPM, and the Makefile writes it into `build/<arch>/generated/Version.swift`
on every build, touching the file only when the version changes.

- `GitVersion.txt` holds the base version, such as `0.2.100`. A `v` in front
  and a label after it (`0.2.100-preview.1`) are allowed.
- The patch goes up by one for each commit on the branch's first-parent
  line after the commit that last changed `GitVersion.txt`. A merge counts
  once, however many commits it brings in.
- The build metadata is the branch and the commit, cut to 12 characters:
  `0.2.103+main.1a2b3c4d5e6f`. Characters other than letters, digits, and
  `-` in a branch name become `.`. A detached checkout leaves the branch out,
  except under GitHub Actions, where it comes from `GITHUB_HEAD_REF` or
  `GITHUB_REF_NAME`.
- `GitVersion.env` holds settings, one `NAME=value` per line, with `#` for
  comments. It accepts `GITVERSION_IGNORE_TAG_VERSION`,
  `GITVERSION_IGNORE_BRANCH_VERSION`, and `GITVERSION_ABBREV` (4 to 40). The
  environment wins over the file. The first two are accepted so the file
  stays the plugin's, but Osmium never takes a version from a tag or a
  branch name either way.
- Outside a Git checkout, such as a source archive, the version is the base
  alone, with a warning. A shallow clone gets a warning too, since its count
  may be short; CI fetches the whole history.

A malformed `GitVersion.txt`, or a name `GitVersion.env` doesn't know, stops
the build with a message saying what's wrong. When a milestone's work begins,
`GitVersion.txt` moves to its band; see the [roadmap](ROADMAP.md).

## Running

```sh
make run                   # aarch64
make run ARCH=x86_64
```

QEMU runs with no display, and the kernel's serial port is your terminal.
The kernel prints a banner and starts a shell: type `help` for its
commands, and `poweroff` to turn the machine off, which ends QEMU with
status 0. `panic` and `fault` stop the kernel, to show the panic path
working; it then halts, so quit QEMU with Ctrl-C. Ctrl-C quits QEMU at once. The QEMU command and machine come
from the architecture's `arch.mk`.

To run commands without typing them, send them on standard input, one to
a line:

```sh
printf 'version\npoweroff\n' | make run
```

```
Osmium 0.4.103+main.f074f730dbd5 booting on x86_64 (QEMU q35)
Cores 4, booted on hardware ID 0
Kernel image 0x0000000000100000 to 0x00000000002a3000 (1676 KiB)
Memory 0x0000000000000000 to 0x000000000009fc00 (639 KiB)
Memory 0x0000000000100000 to 0x0000000007fdf000 (129916 KiB)
Reserved 0x0000000000001580 to 0x00000000000015b8 (1 KiB): PVH start_info
Reserved 0x00000000000015c8 to 0x00000000000016a0 (1 KiB): PVH memory map
Reserved 0x0000000000000000 to 0x0000000000100000 (1 MiB): first 1 MiB, for the BIOS
Usable 0x00000000002a3000 to 0x0000000007fdf000 (128240 KiB)
Pages 32052 free (128208 KiB), 8 holding the page allocator's records
Thread stacks 32 of 32 KiB, each over a guard page
Timer ticking at 100 Hz
Cores 4 running
Type help for a list of commands.
osmium> help
  help      List the commands
  version   Show Osmium's version and the machine
  uptime    Show how long since the boot
  mem       Show the memory in use and free
  threads   List the threads
  kill      End a thread: kill <number>
  sleep     Wait: sleep <milliseconds>
  panic     Stop the kernel with a panic, to test it
  fault     Read memory that isn't mapped, to test faults
  poweroff  Turn the machine off
osmium> threads
     #  State               Time  Name
     0  joining 5          10 ms  boot
     1  running on 0      120 ms  idle
     2  running on 1      100 ms  idle
     3  ready              50 ms  idle
     4  running on 3       20 ms  idle
     5  running on 2       10 ms  shell
osmium> poweroff
Powering off.
```

## Debugging

### In lldb

`make debug` starts QEMU with the CPU stopped and a GDB server on
`localhost:1234`. QEMU waits for a debugger before it starts, and says so:

```
Starting QEMU paused, with a GDB server on localhost:1234.
Attach with: lldb build/aarch64/osmium.elf -o 'gdb-remote localhost:1234'
qemu-system-aarch64: -chardev socket,...: info: QEMU waiting for connection on: disconnected:tcp:::1:1234,server=on
```

In another terminal, use the lldb from the same swift.org toolchain:

```
$ lldb build/aarch64/osmium.elf
(lldb) gdb-remote localhost:1234
(lldb) target modules load --file osmium.elf --slide 0
(lldb) breakpoint set --name kmain
(lldb) continue
```

- `target modules load --slide 0` is needed. Without it, lldb doesn't know
  where the kernel is loaded, and breakpoints never trigger.
- On aarch64, the first stop is at `0x40000000`, in four instructions QEMU
  wrote there to pass the device tree's address in `x0` and jump to the
  kernel. They have no symbols. lldb loads `osmium.elf` while QEMU boots
  `osmium.bin`, which is the same code at the same addresses.
- The kernel is built with `-Osize`, so frames are marked `[opt]`, and
  some variables show as unavailable.
- The kernel's serial output appears in the `make debug` terminal.

`detach` lets the kernel run on; `kill` ends QEMU. `make debug-stop` stops
the QEMU that `make debug` started, if it's still running.

### In VS Code

The repository has a launch configuration for each architecture,
**Osmium: debug kernel (aarch64)** and **(x86_64)**. Each one runs
`make debug` as a task, waits for QEMU's "waiting for connection" line,
attaches with the commands above, and runs `make debug-stop` when the
session ends. It needs:

- the [LLDB DAP extension](https://marketplace.visualstudio.com/items?itemName=llvm-vs-code-extensions.lldb-dap),
  which `.vscode/extensions.json` recommends;
- the `lldb-dap` from the swift.org toolchain on your `PATH`.

A `KERNEL PANIC:` line in the task's output shows up in the Problems panel.

## Reading a panic

When something goes wrong, the kernel prints a panic and stops:

```
KERNEL PANIC: Swift runtime trap: a precondition, overflow, or bounds check failed
  at 0x0000000040081634
  ESR_EL1 0x00000000f2000001
  on thread boot
```

The first line says what happened, and the last names the thread that
was running. With more than one core running, the line before it names
the core, such as `on core 2`. A Swift runtime trap is the most common
cause: a failed `precondition`, an integer overflow, or an index out of
range. `at` is the address of the instruction that was running. Turn it into
a source line with `llvm-symbolizer`, from the same toolchain, and the kernel
that panicked:

```
$ llvm-symbolizer --obj=build/aarch64/osmium.elf 0x0000000040081634
Swift runtime failure: precondition failure
/<compiler-generated>:0:0
$e6Kernel5kmains5NeverOyF
/Volumes/Finnick/Projects/Osmium/Kernel/Main/Kernel.swift:23:5
```

The other lines are the registers that describe the exception:

| Architecture | Line | Means |
| --- | --- | --- |
| aarch64 | `ESR_EL1` | Exception syndrome; bits 31:26 are the exception class |
| aarch64 | `FAR_EL1` | For an abort, the address the code tried to reach |
| x86_64 | `vector` | Exception number, such as 6 (invalid opcode) or 14 (page fault) |
| x86_64 | `error code` | What the CPU pushed with the exception, or 0 |
| x86_64 | `CR2` | For a page fault, the address the code tried to reach |

A stack overflow adds a line saying which stack ran out: the boot stack,
the exception stack, a thread stack by its slot in the pool, or a core's
stack or exception stack by its number.

A panic halts the kernel, so QEMU keeps running until you quit it. In a test
kernel, a panic stops QEMU instead.

## Troubleshooting

- **`Unsupported ARCH`**: the name has to match a folder in `Kernel/Arch/`.
- **`KERNEL PANIC: Can't read the device tree.`** on aarch64: the next line
  says why. `The boot loader passed no device tree.` means QEMU was given
  `osmium.elf` rather than `osmium.bin`; QEMU only passes a device tree to
  an Image. `It's outside the boot map.` means
  the boot loader put the tree beyond the first 1 GiB of RAM, which is
  all the boot map in `Boot.S` covers. `The interrupt controller isn't a
  GICv2...` means QEMU was started with `gic-version=3`; Osmium drives
  only `virt`'s default GICv2.
- **`KERNEL PANIC: The kernel was loaded at the wrong address.`** on aarch64:
  the loader didn't put the Image 512 KiB into RAM at `0x40080000`, where
  it was linked to run.
- **`version.sh: ...`**: `GitVersion.txt` or `GitVersion.env` has something
  the script can't read; the message names it. See [Versions](#versions).
- **`has no Embedded Swift library for ...`**: `swiftc` on your `PATH` is
  Xcode's, or a toolchain without Embedded Swift. Use the swift.org 6.4.3
  toolchain, or point `SWIFTC` at it.
- **`KERNEL PANIC: Out of memory.`**: the next lines say how much was asked
  for and how many pages were free. `0 pages free` with plenty of RAM means
  something allocated before `kmain` set up the page allocator.
- **`KERNEL PANIC: Can't free this heap memory.`**: something freed memory
  twice, or freed a pointer the heap didn't hand out; the next line says
  which. `llvm-symbolizer` on the address in a backtrace from `make debug`
  finds the caller.
- **`cannot create PID file: Cannot lock pid file`** from `make debug`: a
  `make debug` for the same architecture is still running. Run
  `make debug-stop`.
- **`Failed to find an available port: Address already in use`** from
  `make debug`: something else holds the port, such as `make debug` for the
  other architecture. Stop it, or pick another `DEBUG_PORT`. VS Code's
  configurations expect 1234.
- **`osmium-test: couldn't start QEMU`**: QEMU isn't installed, or isn't on
  your `PATH`.
