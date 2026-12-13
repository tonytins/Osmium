/// The shell's fault command reads memory that isn't mapped, which the
/// exception handler reports.
enum Suite {
    static let name: StaticString = "ShellFault"

    static func run(_ run: inout TestRun) {
        run.test("fault faults") { context in
            var shell = Shell(terminal: RecordingTerminal())
            let line: StaticString = "fault"
            #if arch(arm64)
            context.expectPanic("Data abort")
            #else
            context.expectPanic("Page fault")
            #endif
            line.withUTF8Buffer { shell.run(line: ArraySlice($0)) }
        }
    }
}
