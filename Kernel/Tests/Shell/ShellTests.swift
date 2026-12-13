/// The shell reads a line from its terminal, runs the command it names,
/// and says when it doesn't know one. Its input comes from `osmium-test`,
/// through the serial port, and a recording terminal keeps its output.
enum Suite {
    static let name: StaticString = "Shell"

    static func run(_ run: inout TestRun) {
        var shell = Shell(terminal: RecordingTerminal())

        run.test("every command has a name of its own") { context in
            let commands = Shell<RecordingTerminal>.commands
            var unique = true
            for (index, command) in commands.enumerated() {
                for other in commands[(index + 1)...] where other.name.utf8CodeUnitCount == command.name.utf8CodeUnitCount {
                    unique = unique && !command.name.withUTF8Buffer { name in
                        other.name.withUTF8Buffer { name.elementsEqual($0) }
                    }
                }
            }
            context.expect(unique, "no two share a name")
        }

        run.test("help lists every command") { context in
            context.askForInput()
            shell.runOneLine()
            let output = shell.terminal
            context.expect(output.outputContains("osmium> help\n"), "the prompt, and the line echoed")
            context.expect(output.outputContains("\n  help      List the commands\n"), "help")
            context.expect(output.outputContains("\n  version   Show Osmium's version and the machine\n"), "version")
            context.expect(output.outputContains("\n  panic     Stop the kernel with a panic, to test it\n"), "panic")
            context.expect(output.outputContains("\n  fault     Read memory that isn't mapped, to test faults\n"), "fault")
            context.expect(output.outputContains("\n  poweroff  Turn the machine off\n"), "poweroff")
            shell.terminal.clear()
        }

        run.test("version shows the version and the machine") { context in
            shell.runOneLine()
            #if arch(arm64)
            context.expect(shell.terminal.outputIs("osmium> version\nOsmium test on aarch64 (QEMU virt)\n"), "the version line")
            #elseif arch(x86_64)
            context.expect(shell.terminal.outputIs("osmium> version\nOsmium test on x86_64 (QEMU q35)\n"), "the version line")
            #endif
            shell.terminal.clear()
        }

        run.test("a command it doesn't know is named, not run") { context in
            shell.runOneLine()
            context.expect(
                shell.terminal.outputIs("osmium> frobnicate now\nUnknown command: frobnicate. Type help for a list.\n"),
                "the unknown command's name",
            )
            shell.terminal.clear()
        }

        run.test("a line of spaces runs nothing") { context in
            shell.runOneLine()
            context.expect(shell.terminal.outputIs("osmium>    \n"), "only the prompt and the echo")
            shell.terminal.clear()
        }
    }
}
