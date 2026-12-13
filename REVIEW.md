# Review Guide

Use this checklist when reviewing a change to Osmium. It's adapted from
[CityLimits' review guide](https://github.com/tonytins/citylimits/blob/main/REVIEW.md),
with checks for a kernel. The rules it checks against are in
[AGENTS.md](AGENTS.md).

## Before reviewing

- Read the change description and the relevant code, tests, and docs.
- Identify what the kernel should now do, or the problem the change
  addresses.
- Check the available build, test, and CI results. Run `make test` on both
  architectures and `swift test` when the change or its verification
  warrants it, and boot the kernel with `make run` when what it does
  changed. Report checks that couldn't be run, such as real hardware.

## Review checklist

- Does the behaviour match the stated intent, on both aarch64 and x86_64?
- **Stability:** Can anything in the change hang or fault the machine
  without a message? Does every new failure end in a `panic` that says
  what went wrong?
- **Panic path:** Can code that runs during a panic or an exception fault
  in turn? Is any address it reads checked first?
- **Voice:** Does every new panic, boot line, and shell message say what
  happened and stop, as AGENTS.md's Voice section asks?
- **Hardware:** Does every register, bit, port, and address name where it
  comes from: a register, a spec section, or QEMU's machine? Is anything
  QEMU-specific called out as such?
- **Boot loader data:** Is everything read from what the boot loader
  passed, such as the device tree, bounds-checked before it's read, with
  anything unsupported refused rather than guessed at?
- **Assembly and C:** Is it limited to what Swift can't express, in
  `Bridge.h`, `Runtime/`, or a `Boot.S`? Do the declarations in `Bridge.h`
  match the definitions?
- **Heap:** Does anything allocate before `pageAllocator` is set up, on
  the panic or exception path, or in an interrupt handler? A class, `Array`, `String`, or string
  interpolation allocates. Does a new suite that allocates check every
  page comes back, as `SwiftTypes` does?
- **Architectures:** Does a change to `Kernel/Core/` build and pass on both?
  Does a new `Platform` member exist in every `Arch` folder and in
  `Kernel/Arch/README.md`?
- **Build:** Does the change keep the build free of warnings, and does a
  second `make` rebuild nothing?
- **Dependencies:** Are new packages, toolchain versions, or QEMU
  requirements approved, called out, and in a change of their own?
- **Tests:** Does a suite cover the changed kernel behaviour, including a
  new kind of panic or fault? Would it fail without the change? Do parser
  changes have host tests with recorded output?
- **Docs:** Are the README, `docs/`, `Kernel/Arch/README.md`, and
  `AGENTS.md` accurate after the change? Do they describe only what has
  been shown to work?

## Writing review comments

- Report concrete correctness, stability, portability, or missing-test
  concerns. Don't block changes on personal style preferences.
- Make each comment specific, constructive, and actionable. Point to the
  smallest relevant location and explain the impact and a useful next step.
- Prioritize findings by impact:
  - **Blocking**: stops the kernel from building or booting on either
    architecture, or makes it hang or fault silently.
  - **High**: breaks a test suite, the panic path, or a documented command.
  - **Medium**: causes a limited but meaningful behaviour or reliability
    issue, or leaves docs describing something that isn't true.
  - **Low**: a small edge case or non-blocking improvement.
- If no actionable issues remain, say so and note any important checks that
  were not run.
