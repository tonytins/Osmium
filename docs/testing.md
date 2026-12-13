# Testing

Osmium's kernel tests run on the kernel itself, under QEMU, the way
[Cosmos](https://github.com/CosmosOS/Cosmos) tests its kernels. Each suite
is a small kernel of its own. It boots, runs its tests, reports each result
on the serial port, and stops QEMU. A host tool, `osmium-test`, reads that
output and decides whether the suite passed.

The host tool has ordinary tests too, with Swift Testing.

## Running the tests

```sh
make test                  # every suite, on aarch64
make test ARCH=x86_64      # every suite, on x86_64
make test SUITES=Formatting
make test SUITES="Traps Faults"
swift test                 # the host tools' tests
```

`make test` builds a kernel for each suite, builds `osmium-test`, and runs
every suite even after one fails. It fails if any suite did.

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

A failing suite shows what failed and the kernel's whole serial output:

```
FAIL Formatting: 4 of 5 tests passed
  failed: decimal has no leading zeros: ten digits (got "1234567890")
  serial output:
  | SUITE START Formatting
  | TEST PASS hex pads to 16 digits
  | TEST PASS hex uses lowercase digits
  | TEST PASS hex shows the full width
  | TEST FAIL decimal has no leading zeros: ten digits (got "1234567890")
  | TEST PASS decimal shows the largest value
  | SUITE DONE 4/5
```

A suite that hangs is stopped after `TEST_TIMEOUT` seconds (60 by default)
and fails.

## Writing a suite

A suite is a folder in `Kernel/Tests/` holding Swift files that define an
`enum Suite`. The folder's name is the name `SUITES` takes. The Makefile
finds new folders by itself.

```swift
// Kernel/Tests/Formatting/FormattingTests.swift
enum Suite {
    static let name: StaticString = "Formatting"

    static func run(_ run: inout TestRun) {
        run.test("hex pads to 16 digits") { context in
            context.expect(hex(0), equals: "0x0000000000000000", "zero")
        }
        run.test("decimal has no leading zeros") { context in
            context.expect(decimal(10), equals: "10", "two digits")
        }
    }

    private static func hex(_ value: UInt) -> TextCapture {
        var capture = TextCapture()
        formatHex(value) { capture.append($0) }
        return capture
    }
    // ...
}
```

A suite is compiled with `Kernel/Core`, the architecture's folder,
`Kernel/Shell`, and the harness in `Kernel/Testing`, with `KERNEL_TESTS`
defined. It isn't compiled with `Kernel/Main`, so it can't call the real
kernel's `kmain`. Nor does it get the version Git gives, so a new commit
doesn't rebuild every suite: `Version.text` is `test`.

The harness, in `Kernel/Testing/Testing.swift`:

| API | Does |
| --- | --- |
| `run.test(_ name:, _ body:)` | Runs one test and reports it |
| `context.expect(_ condition:, _ message:)` | Fails the test with `message` if `condition` is false |
| `context.expect(_ capture:, equals:, _ message:)` | Fails the test if a `TextCapture` doesn't hold exactly the text given, and reports what it held |
| `context.expectPanic(_ message:)` | Says the test will end the suite in a panic whose message starts with `message` |
| `context.expectPowerOff()` | Says the test will end the suite by turning the machine off, with no `SUITE DONE` |
| `context.askForInput()` | Tells the runner the suite is ready for its `input` file, which then arrives on the serial port |
| `TextCapture` | Collects up to 32 bytes of output, such as a formatter's, to compare |
| `RecordingTerminal` | A `Terminal` for the shell that reads the serial port and keeps what's written, for `outputIs(_:)` and `outputContains(_:)` to check |
| `context.memory` | The `BootMemory` `Platform.start(bootArgument:)` read when the suite booted |
| `context.reachable` | The RAM `mapMemory` made reachable when the suite booted |
| `TestInterrupt.handler` | A C function the interrupt `Platform.sendTestInterrupt()` sends runs, so a suite can run code in an interrupt handler; while it's nil, that interrupt panics as unexpected |

A test kernel starts the platform just after `SUITE START`, so a panic
while reading what the boot loader passed, such as a bad device tree, fails
the suite as an unexpected panic. It sets up `pageAllocator` from the
usable memory too, after mapping all RAM, then turns interrupts on,
starts the timer, and starts the other cores, as the real kernel does, so
every suite runs with ticks arriving and every core running, and every
panic suite stops the other cores first. A suite that needs memory of its own to change, such as
`PageAllocator`, borrows pages from it and gives them back.

Threads run on every core at once and the timer preempts them, so a
test that starts threads must treat what they share as shared: change a
variable two threads use inside a `SpinLock`, read one a thread spins on
through an `Atomic`, start a thread with `onCore:` when the test depends
on where it runs, and wait for a state, by yielding or joining, rather
than expect it after a single yield. A suite that checks only the
switches threads ask for can stop its core's timer with
`Platform.stopTimer()` and pin its threads to that core, as `Threads`
does, so nothing preempts them, but then it can't sleep.

To check that code run in an interrupt never allocates, compare
`heap.allocations`, which counts the heap's allocations, before and
after it, as the `BoundedQueue` suite does.

In a test kernel, every interrupt starts by overwriting every register a
function may change (`scramble_caller_saved_registers` in `Boot.S`), so a
register the interrupt entry code forgot to save is lost on every tick,
not only when the handler happens to use it. The `Timer` suite fills the
registers with patterns while ticks arrive and checks them afterward.

Every suite boots with the architecture's `QEMU_FLAGS`, with 128 MiB of
RAM. A suite that needs a different machine puts QEMU options on one line
in a `qemu-flags` file in its folder, and `make test` adds them for that
suite alone. QEMU takes the last `-m` it's given, so `Paging`'s file,
`-m 5000M`, gives it RAM past the boot map on both architectures and past
x86_64's PCI hole.

A suite that reads the serial port puts what to send in an `input` file in
its folder, and calls `context.askForInput()` once it's ready to receive:
a byte sent before then may be lost. `make test` passes the file to
`osmium-test` with `--input`, which sends it as is, every byte, with no
escapes, once the suite asks. Lines end in `\n`, as on Unix. A suite fails if it asks without an
`input` file, asks more than once, or has one and never asks.

### Fixtures

`Kernel/Testing/Fixtures.S` puts data into every test kernel, each piece
in its own section, so the linker drops what a suite doesn't use.
`Kernel/Bridge.h` gives Swift its address and size.

| Fixture | Holds |
| --- | --- |
| `fixture_virt_dtb_address()`, `fixture_virt_dtb_size()` | QEMU's device tree for `-M virt -cpu cortex-a72 -m 128M`, from `Fixtures/virt.dtb` |
| `fixture_reserved_dtb_address()`, `fixture_reserved_dtb_size()` | A small device tree with a `/memreserve/` entry and `/reserved-memory` children, compiled from `Fixtures/reserved.dts` |
| `fixture_interrupts_dtb_address()`, `fixture_interrupts_dtb_size()` | A small device tree with UARTs whose interrupts differ, compiled from `Fixtures/interrupts.dts` |
| `fixture_cores_dtb_address()`, `fixture_cores_dtb_size()` | A small device tree whose `/cpus` lists nine usable cores and one disabled, compiled from `Fixtures/cores.dts` |
| `fixture_pvh_start_info_address()`, `fixture_pvh_start_info_size()` | QEMU's PVH `start_info` and its nine-entry memory map for `-M q35 -m 128M`, written out in `Fixtures.S` |
| `fixture_scratch_address()`, `fixture_scratch_size()` | 16 KiB of zeroed memory, for a copy of a fixture a test changes |

`DeviceTree` and `StartInfo` read their fixture as it is, then copy it to
the scratch memory with one thing broken for each failure they check. Each
also checks what the boot itself passed on its own architecture. To
refresh the fixture from a newer QEMU:

```sh
qemu-system-aarch64 -M virt,dumpdtb=virt.dtb -cpu cortex-a72 -m 128M
dtc -I dtb -O dtb virt.dtb -o Kernel/Testing/Fixtures/virt.dtb
```

`dtc` packs it, dropping the free space QEMU leaves, from 1 MiB to about
8 KiB. The `start_info` fixture was read with lldb, stopped at `kmain` in
`make debug ARCH=x86_64`: `start_info` is at the address in `rdi`, and
its memory map at `memmap_paddr`, 40 bytes in. After changing
`reserved.dts`, `interrupts.dts`, or `cores.dts`, compile it again with `dtc`, as for
`reserved.dts`:
`dtc -I dts -O dtb Kernel/Testing/Fixtures/reserved.dts -o Kernel/Testing/Fixtures/reserved.dtb`.

A test reports only its first failure. Keep in mind:

- **The heap works** in suites, as in the kernel: classes, `Array`,
  `String`, and interpolation. A suite that allocates can compare
  `pageAllocator.freePages` before and after, as `SwiftTypes` does, to catch
  a leak. The harness's own reporting doesn't allocate, so a broken heap
  still gets reported.
- **No colons in test names.** A colon ends the name in a `TEST FAIL`
  line, so a test whose name has one fails with a message saying so.
- **One panic per suite.** A panic ends the kernel. To test a panic or a
  fault, give it a suite of its own, call `context.expectPanic` just
  before the code that should panic, and make sure the compiler can't
  remove that code. `Traps` and `Faults` are examples. The suite then
  passes only if that panic happens.
- **Powering off ends a suite too.** A suite that turns the machine off
  calls `context.expectPowerOff` just before, as `ShellPowerOff` does.
  It then passes only if QEMU exits by itself, with no panic and no
  `SUITE DONE`. A suite expects a panic or a power off, not both.
- **Name the architecture when it matters**, with `#if arch(arm64)`, as
  `Faults` does for the fault each architecture reports.

## The serial protocol

A test kernel writes these lines, each ending in `\r\n`:

| Line | Means |
| --- | --- |
| `SUITE START <suite>` | The suite started |
| `TEST PASS <test>` | A test passed |
| `TEST FAIL <test>: <message>` | A test failed |
| `SUITE EXPECT PANIC <prefix>` | The suite will end in a panic starting with `<prefix>` |
| `SUITE EXPECT POWER OFF` | The suite will end by turning the machine off |
| `SUITE WAITING FOR INPUT` | The suite is ready for its input, which the runner sends once |
| `SUITE DONE <passed>/<total>` | Every test ran |
| `KERNEL PANIC: <message>` | The kernel panicked; detail lines indented by two spaces follow |

`osmium-test` ignores any other line. A suite passes when:

- it started;
- QEMU stopped before the timeout;
- it asked for input once if it has an `input` file, and never if not;
- no test failed;
- and one of these:
  - it expected a panic and got one with the right message;
  - it expected a power off, and QEMU exited with no panic and no
    `SUITE DONE`;
  - it expected neither, ran at least one test, reached `SUITE DONE`,
    and the counts there match the `TEST` lines.

The output can't tell a power off from another way QEMU exits by
itself, such as a triple fault with `-no-reboot`, so a power-off suite
passing shows the kernel got as far as asking, and that QEMU then
stopped.

The rules are in `Sources/TestProtocol/SuiteReport.swift`.

Test kernels stop QEMU when they finish, or when they panic, through
`Platform.exitQEMU`: semihosting on aarch64, and the `isa-debug-exit`
device on x86_64. `make test` adds the QEMU options for these from each
`arch.mk`'s `QEMU_TEST_FLAGS`. QEMU's exit status only stops things
promptly; on x86_64 it can't even be 0. The verdict always comes from the
serial output.

## osmium-test

`make test` runs `osmium-test` once per suite. Run it yourself to try a
single kernel, or other QEMU options:

```sh
swift build --product osmium-test
$(swift build --show-bin-path)/osmium-test --timeout 30 -- \
    qemu-system-aarch64 -M virt -cpu cortex-a72 -m 128M -smp 4 \
    -semihosting-config enable=on,target=native \
    -display none -serial stdio -no-reboot \
    -kernel build/aarch64/tests/Formatting.elf
```

| Option | Does |
| --- | --- |
| `--timeout <seconds>` | Stop QEMU and fail the suite after this long (default 60) |
| `--format text` or `json` | Report for people, or as one JSON object per suite |
| `--input <file>` | Send this file to the serial port when the suite writes `SUITE WAITING FOR INPUT` |
| `--show-output` | Show the serial output even when the suite passes |

QEMU's serial port must be its standard input and output
(`-serial stdio`). Its standard input is closed unless `--input` is
given; then it's a pipe that stays open until QEMU exits, and the runner
reads QEMU's output as it arrives so it can send the file when the cue
comes.

It exits 0 when the suite passed, 1 when it failed, 2 when QEMU couldn't
start, and 64 for a wrong command line.

With `--format json` (in `make test`, `TEST_RUNNER_FLAGS="--format json"`),
each suite is one line of JSON. Shown formatted:

```json
{
    "output": "SUITE START Traps\r\nSUITE EXPECT PANIC Swift runtime trap\r\nKERNEL PANIC: Swift runtime trap: a precondition, overflow, or bounds check failed\r\n  at 0x000000004008168c\r\n  ESR_EL1 0x00000000f2000001\r\n",
    "passed": true,
    "report": {
        "expectedPanic": "Swift runtime trap",
        "panic": {
            "details": [
                "at 0x000000004008168c",
                "ESR_EL1 0x00000000f2000001"
            ],
            "message": "Swift runtime trap: a precondition, overflow, or bounds check failed"
        },
        "problems": [],
        "suite": "Traps",
        "tests": []
    }
}
```

A field with no value, such as `done` for a suite that panicked, is left
out.

## Host tests

`swift test` runs the Swift Testing tests in `Tests/TestProtocolTests`,
which feed serial output to the parser: output recorded from real kernels,
and variations that should fail. When a kernel's output changes in a way
the parser should notice, record the new output there.

`Tests/TestRunnerTests` runs the runner's QEMU handling against bash
scripts standing in for QEMU, checking that input is sent when a suite
asks and not before, that standard input is closed without it, and that
input nothing reads doesn't hold up a run. These tests need `bash` on
`PATH`.

It also runs `Tests/VersionScriptTests`, which makes throwaway Git
repositories, commits to them, and checks what `tools/version.sh` prints.
Git runs with no global or system configuration there, so settings such as
commit signing don't change the result. These tests need `git` on `PATH`.

## CI

`.github/workflows/kernel.yml` runs on every push to `main`, on pull
requests, and by hand. On Ubuntu 24.04 with the `swift:6.4.3-noble` image
and QEMU from apt, it runs:

- `swift build` and `swift test`, once;
- for each of aarch64 and x86_64: `make version`, `make`, a boot with
  `make run` whose shell is sent `version` and `poweroff`, which must
  answer `version` and reach "Powering off.", and `make test`.

The kernel job checks out the whole history (`fetch-depth: 0`), since the
version counts commits, and marks the checkout safe for Git, since the
container's user doesn't own it.
