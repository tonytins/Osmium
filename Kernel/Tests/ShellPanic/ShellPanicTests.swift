/// The shell's panic command stops the kernel through `panic`.
enum Suite {
    static let name: StaticString = "ShellPanic"

    static func run(_ run: inout TestRun) {
        run.test("panic panics") { context in
            var shell = Shell(terminal: RecordingTerminal())
            let line: StaticString = "panic"
            context.expectPanic("Panic requested from the shell.")
            line.withUTF8Buffer { shell.run(line: ArraySlice($0)) }
        }
    }
}
