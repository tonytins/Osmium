# Project Guidelines

## Project Structure

Osmium is a hobby operating system by Tony Bark, written in Embedded Swift,
running on bare metal for `aarch64` and `x86_64` under QEMU.

- `Kernel/Core/` holds portable Swift that every kernel shares: the console,
  number formatting, `panic`, the memory map, the readers for the device
  tree, PVH's `start_info`, and ACPI's MADT, the cores, spin locks,
  mapping RAM, the page allocator, the heap, the tick count, threads, and
  the bounded queue threads and interrupts hand work over in.
- `Kernel/Arch/<arch>/` holds one architecture: `Boot.S`, `linker.ld`,
  `arch.mk`, `Platform.swift`, and `Exceptions.swift`. What each folder must
  provide is in [Kernel/Arch/README.md](Kernel/Arch/README.md). `ARCH` picks
  the folder at build time; there's no protocol and no runtime dispatch.
- `Kernel/Shell/` holds the shell, which every kernel builds: the
  `Terminal` protocol it runs on, and its commands, a table in
  `Commands.swift`.
- `Kernel/Main/` holds `kmain` for the real kernel, which ends by starting
  the shell.
- `Kernel/Testing/` is the test harness, with its own `kmain` and
  fixtures (`Fixtures.S`, `Fixtures/`), and
  `Kernel/Tests/<Suite>/` holds one suite per folder. Each suite builds into
  its own test kernel.
- `Kernel/Runtime/` holds the C library functions compiled code calls,
  and storage assembly needs at a fixed address, such as
  `thread_stack_pointers` and `core_numbers`. `Kernel/Bridge.h` declares everything C and
  assembly give to Swift.
- `Sources/TestProtocol/` reads a test kernel's serial output and decides
  whether the suite passed. `Sources/TestRunner/` is `osmium-test`, which
  boots a test kernel in QEMU and sends a suite its input.
  `Tests/TestProtocolTests/` covers the parser, and `Tests/TestRunnerTests/`
  the runner's handling of QEMU.
- `tools/version.sh` works out the version from `GitVersion.txt`,
  `GitVersion.env`, and Git, for the Makefile to build into the kernel.
  `Tests/VersionScriptTests/` runs it against throwaway repositories.

Never commit build output (`build/`, `.build/`, `.swiftpm/`, `site/`).

## Build and Test

```sh
make run                   # build and boot aarch64 to its shell; Ctrl-C quits
make run ARCH=x86_64
make test                  # boot every kernel test suite on aarch64
make test ARCH=x86_64
swift test                 # host tool tests
make debug                 # boot paused for lldb; see docs/development.md
```

The first five must pass, on both architectures, before a change is
done. Boot the kernel too when a change affects what it does: a passing
suite doesn't show that the real kernel still boots. Send its shell
commands on standard input, such as `printf 'version\npoweroff\n' | make
run`, so it powers off rather than waiting at the prompt.

- The kernel needs a swift.org toolchain (the version in `.swift-version`),
  not Xcode's, since only the former ships the Embedded Swift library for
  bare-metal targets and `ld.lld`. The Makefile says so when it's missing.
- The Makefile drives `swiftc`, `clang`, and `ld.lld` directly. SwiftPM only
  builds the host tools.
- A suite reports on the serial port in the protocol documented in
  `Sources/TestProtocol/SuiteReport.swift`, and `osmium-test` decides the
  verdict from that output, not from QEMU's exit status. A suite that should
  panic announces it with `context.expectPanic(_:)` first, so the panic and
  exception paths are tested like everything else, and one that turns the
  machine off announces it with `context.expectPowerOff()`.
- CI (`.github/workflows/kernel.yml`) runs the same commands on Ubuntu 24.04
  with the `swift:6.4.3-noble` image and QEMU from apt.

## Embedded Swift

- Follow the `swift-guidelines` skill in `.agents/skills`. Where it
  disagrees with this file or with what Embedded Swift allows, this file
  wins.
- The heap (`Kernel/Core/Heap.swift`) gives the kernel classes, `Array`,
  `String`, `Dictionary`, and string interpolation. Never allocate in code
  that runs before `kmain` sets up `pageAllocator` (`Platform.start`, the
  boot readers, the page allocator, and the heap itself), during a panic
  or an exception (`panic`, `Console`, `arch_exception`), where the heap
  may be what broke, or in an interrupt handler (`arch_interrupt`), which
  may have interrupted the heap. Use structs, `StaticString`, `InlineArray`, and the
  `Console.write` overloads there, as before.
- The linker drops unused runtime code (`-function-sections` with
  `--gc-sections`), and links only the Unicode tables a kernel uses. Using
  `String` adds about 750 KiB to a kernel.
- Keep C and assembly to what Swift can't express, in `Kernel/Bridge.h`,
  `Kernel/Runtime/`, and the `Boot.S` files.
- Name the register, bit, or spec section behind every magic number, as the
  existing code does.

## Golden Rules

### Design Process

- **Iterate.** A first design or name is a draft. Rebuild clumsy parts as understanding improves.
- **Ask when a decision is open**, and explain the reasoning behind what you suggest. A request that starts a discussion ("discuss", "brainstorm", a question) gets an answer, not code.
- **Do one thing.** Give each program, function, type, command, or interface one clear purpose. Split separate jobs instead of growing an old one with unrelated options.
- **Make the pieces work together.** Prefer clear boundaries, simple inputs and outputs, and composition over monolithic machinery. Keep output free of extras and don't require interaction when composition can work.
- **Start small and try it.** Build a prototype early, keep it portable and understandable, and rebuild the clumsy parts. Prefer reuse and plain formats over local efficiency or custom interfaces that trap the work.
- **Keep it simple.** When approaches meet the same need, prefer the one with fewer parts, assumptions, and special cases. Don't mistake less code or a direct first version for simplicity: choose the shape that is easiest to understand, change, and get right, such as an interface that keeps policy apart from mechanism or a table in place of a branch chain. Keep complexity when a real requirement needs it; don't add machinery for a feature the project doesn't need yet.
- **Say what you're unsure of**: assumptions, unverified behavior, and what needs testing.

### Never Crash (Outranks Feature Work)

There's no host process underneath, because Osmium is the host: anything that
goes wrong stops the machine, often with no explanation. Stability outranks
features.

- **Stop with a reason.** When carrying on would mean running with bad
  state, call `panic` with a message that says what went wrong. Never halt or
  loop silently where a message could be written.
- **Check what the boot assumes.** Each architecture checks the CPU state it
  depends on (`Platform.start(bootArgument:)`, or `Boot.S` where Swift can't
  run yet) and reports what's wrong. The same goes for what the boot loader
  passes: check every offset and length before reading it, as the device
  tree reader does.
- **Keep the panic path safe.** Code that runs during a panic or an exception
  must not fault: check an address is inside the kernel image before reading
  it, as `isSwiftTrap` does. A panic during a panic halts without writing.
- **Test the failure paths.** A new kind of panic or fault gets a suite that
  triggers it and expects it.

### Voice

Trust the reader. Lead with the outcome or decision, explain only what matters, and stop. Use clear, direct language and avoid padding.

- State what happened. Don't add a reason when the fact already says it.
- Give a remedy only when it is not obvious and the reader needs it.
- Explain uncertainty and trade-offs when they affect a decision.
- Keep questions for decisions the reader must make.
- Don't make software or an agent talk about itself.

### Credits

Document software in its own terms. Describe what it does and why it exists without repeatedly naming larger works that inspired it.

- If another work is a meaningful inspiration, give it credit once in a dedicated `Credits` section or changelog.
- Do not repeat that credit throughout documentation or code unless it remains necessary for context.
- Credit directly derived code at the relevant place, such as beside the implementation in a comment.
- Credit a comparison or adaptation separately when it is useful for understanding an edge case or a direct relationship to the larger work.

## Keeping Docs Current

Describe only what works today.

- [README.md](README.md) when setup, commands, or status change.
- [docs/development.md](docs/development.md) when setup, commands, Makefile
  variables, or debugging change.
- [docs/testing.md](docs/testing.md) when the harness, the protocol, the
  runner, or CI change.
- [docs/architecture.md](docs/architecture.md) when boot, memory layout,
  exceptions, or the current limits change.
- [Kernel/Arch/README.md](Kernel/Arch/README.md) when what an architecture
  provides changes.
- [docs/ROADMAP.md](docs/ROADMAP.md): tick what landed, move releases
  between stages, and add a revision-history line. Leave scope decisions,
  and starting a new release, to Tony Bark.
- This file when the layout or rules change, and [REVIEW.md](REVIEW.md)
  when the checks a review should make change.

State breaking changes, new dependencies, and anything you couldn't verify,
such as real hardware, in the summary or commit message.

## Personal Configuration

Keep personal preferences and machine-specific guidance in git-ignored
`*.local` files or directories (such as `AGENTS.local.md`), rather than in
shared project instructions. Check for relevant local guidance before
environment-specific work. You can create or update these files for details
such as:

- Coding preferences
- Local build and development environment
- Personal shortcuts or workflows
