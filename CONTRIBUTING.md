# Contributing

Thanks for taking a look. Osmium is a small hobby project, so expect a
relaxed pace, but changes are held to the same standard as production code.

## Before you start

For anything bigger than a fix, open an issue first so we can agree on the
approach. The kernel is early and a lot of its shape is still being decided;
[docs/architecture.md](docs/architecture.md#current-limits) lists what's
known to be missing.

Setup is in [docs/development.md](docs/development.md). The project's rules,
including Never Crash, are in [AGENTS.md](AGENTS.md), and reviews follow
[REVIEW.md](REVIEW.md).

## Making a change

- **Keep both architectures working.** A change to `Kernel/Core/` has to
  build and pass on aarch64 and x86_64. A change to one architecture
  shouldn't break the other.
- **Add a test.** Kernel behavior goes in a suite under `Kernel/Tests/` (see
  [docs/testing.md](docs/testing.md#writing-a-suite)); host tool behavior in
  `Tests/` with Swift Testing.
- **Run everything before sending it:**

  ```sh
  make test ARCH=aarch64
  make test ARCH=x86_64
  swift test
  ```

  Boot the result too (`make run`), when the change affects what the
  kernel does.
- **Update the docs** when you change behavior, a command, or a limit.
- **Explain hardware details.** Name the register, bit, or spec section a
  magic number comes from, as the existing code does.

## Style

- Indent with four spaces and end lines with LF.
- Prefer common words over jargon, and plain short sentences in comments.
  Comments say why, not what the next line does.
- Keep C and assembly to what Swift can't express, and keep it in
  `Kernel/Bridge.h`, `Kernel/Runtime/`, and the `Boot.S` files.
- Validate input and report errors explicitly. A kernel error should panic
  with a clear message rather than carry on with bad state.

## Commits and pull requests

- One logical change per commit, with a subject that says what changed and a
  body that says why, when it isn't obvious.
- Pull requests run CI on both architectures. Include what you tested and
  anything you couldn't, such as real hardware.

## License

Osmium is under the [BSD 3-Clause License](LICENSE). By contributing, you
agree that your contributions are licensed under it too.
