import Synchronization

/// The shell's everyday commands: `uptime`, `mem`, `threads`, `sleep`, and
/// `kill`, with the arguments they refuse. The command lines come from
/// this suite's `input` file, through `osmium-test`.
enum Suite {
    static let name: StaticString = "ShellCommands"

    /// Read in a loop that never yields, so it must be an atomic.
    private static let spins = Atomic<UInt>(0)

    /// What the shell running in a thread of its own wrote.
    nonisolated(unsafe) private static var threadOutput: [UInt8] = []

    static func run(_ run: inout TestRun) {
        var shell = Shell(terminal: RecordingTerminal())

        run.test("uptime shows the time since the boot") { context in
            context.askForInput()
            shell.runOneLine()
            context.expect(shell.terminal.outputContains("osmium> uptime\nUp 0:00:"), "hours, minutes, and seconds")
            // "1 tick" so soon after the boot, "ticks" later.
            context.expect(shell.terminal.outputContains(" at 100 Hz\n"), "the ticks")
            shell.terminal.clear()
        }

        run.test("mem shows the pages, the heap, and the input") { context in
            shell.runOneLine()
            context.expect(shell.terminal.outputContains("\nPages   "), "the pages")
            context.expect(shell.terminal.outputContains(" free ("), "how much is free")
            context.expect(shell.terminal.outputContains("of 4 KiB each"), "the page size")
            context.expect(shell.terminal.outputContains("\nHeap    "), "the heap")
            context.expect(shell.terminal.outputContains("\nInput   "), "the input")
            shell.terminal.clear()
        }

        run.test("threads lists each thread") { context in
            shell.runOneLine()
            context.expect(shell.terminal.outputContains("\n     #  State               Time  Name\n"), "the heading")
            context.expect(shell.terminal.outputContains("\n     0  running on 0  "), "the boot thread, running the shell on the first core")
            context.expect(shell.terminal.outputContains(" ms  boot\n"), "named boot")
            context.expect(shell.terminal.outputContains("\n     1  ready       "), "the idle thread, ready")
            context.expect(shell.terminal.outputContains(" ms  idle\n"), "named idle")
            shell.terminal.clear()
        }

        run.test("sleep waits as long as asked") { context in
            let before = Clock.ticks
            shell.runOneLine()
            context.expect(Clock.ticks - before >= 5, "50 ms, five ticks")
            context.expect(shell.terminal.outputIs("osmium> sleep 50\n"), "nothing written")
            shell.terminal.clear()
        }

        run.test("sleep refuses a missing, too long, malformed, or overflowing time") { context in
            for _ in 0..<4 {
                shell.runOneLine()
                context.expect(
                    shell.terminal.outputContains("\nsleep needs one time in milliseconds, up to a day (86400000).\n"),
                    "the usage",
                )
                shell.terminal.clear()
            }
        }

        run.test("kill refuses what it can't end") { context in
            shell.runOneLine()
            context.expect(shell.terminal.outputContains("\nkill needs one thread number, as threads shows them.\n"), "no number")
            shell.terminal.clear()
            shell.runOneLine()
            context.expect(shell.terminal.outputContains("\nThere's no thread 99.\n"), "a number no thread has")
            shell.terminal.clear()
            shell.runOneLine()
            context.expect(shell.terminal.outputContains("\nThread 0 (boot) never ends.\n"), "the boot thread")
            shell.terminal.clear()
            shell.runOneLine()
            context.expect(shell.terminal.outputContains("\nThread 1 (idle) never ends.\n"), "the idle thread")
            shell.terminal.clear()
        }

        run.test("kill ends a thread, once") { context in
            spins.store(0, ordering: .relaxed)
            guard let spinner = try? Threads.start(name: "spinner", {
                while true {
                    spins.wrappingAdd(1, ordering: .relaxed)
                }
            }) else {
                context.expect(false, "the spinner starts")
                return
            }
            context.expect(spinner.entry == 1 + Cores.count, "the first free entry, after the idle threads")
            while spins.load(ordering: .relaxed) == 0 {
                Threads.yield()
            }
            shell.runOneLine()
            context.expect(shell.terminal.outputContains("\nEnded thread 5 (spinner).\n"), "ended")
            context.expect(Threads.state(of: spinner) == .finished, "finished")
            shell.terminal.clear()
            shell.runOneLine()
            context.expect(shell.terminal.outputContains("\nThread 5 (spinner) has already ended.\n"), "already ended")
            shell.terminal.clear()
            context.expect((try? Threads.join(spinner)) == .ended, "joining it says it was ended")
        }

        run.test("kill won't end the shell's own thread") { context in
            // The entry the spinner gave back, so `kill 5` names this one.
            guard let thread = try? Threads.start(name: "shell", {
                var shell = Shell(terminal: RecordingTerminal())
                shell.runOneLine()
                Suite.threadOutput = shell.terminal.output
                return 0
            }) else {
                context.expect(false, "the shell's thread starts")
                return
            }
            context.expect(thread.entry == 1 + Cores.count, "entry 5")
            _ = try? Threads.join(thread)
            let expected: StaticString = "\nThe shell can't end its own thread.\n"
            let found = expected.withUTF8Buffer { text in
                threadOutput.count >= text.count
                    && (0...(threadOutput.count - text.count)).contains { threadOutput[$0..<($0 + text.count)].elementsEqual(text) }
            }
            context.expect(found, "it says to use poweroff")
        }
    }
}
