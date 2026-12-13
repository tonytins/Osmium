/// The shell edits the line as it's typed: a backspace fixes a typo, an
/// arrow key's escape sequence leaves nothing behind, and ctrl-U starts
/// the line over. The keystrokes come from this suite's `input` file,
/// through `osmium-test`.
enum Suite {
    static let name: StaticString = "ShellEditing"

    static func run(_ run: inout TestRun) {
        var shell = Shell(terminal: RecordingTerminal())

        run.test("a backspace fixes a typo") { context in
            context.askForInput()
            shell.runOneLine()
            context.expect(shell.terminal.outputContains("verz\u{8} \u{8}sion\n"), "the z erased on the screen")
            context.expect(shell.terminal.outputContains("\nOsmium test on "), "version ran")
            shell.terminal.clear()
        }

        run.test("an arrow key leaves nothing, and ctrl-U starts over") { context in
            shell.runOneLine()
            context.expect(
                shell.terminal.outputContains("osmium> help\u{8} \u{8}\u{8} \u{8}\u{8} \u{8}\u{8} \u{8}version\n"),
                "help typed, then erased",
            )
            context.expect(shell.terminal.outputContains("\nOsmium test on "), "version ran, not help")
            context.expect(!shell.terminal.outputContains("Unknown"), "nothing stray in the line")
            shell.terminal.clear()
        }

        run.test("a line erased to nothing runs nothing") { context in
            shell.runOneLine()
            context.expect(
                shell.terminal.outputIs("osmium> frob\u{8} \u{8}\u{8} \u{8}\u{8} \u{8}\u{8} \u{8}\n"),
                "typed, erased, and nothing run",
            )
            shell.terminal.clear()
        }
    }
}
