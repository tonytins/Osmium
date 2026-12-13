/// The shell's poweroff command turns the machine off, so QEMU exits with
/// no SUITE DONE.
enum Suite {
    static let name: StaticString = "ShellPowerOff"

    static func run(_ run: inout TestRun) {
        run.test("poweroff turns the machine off") { context in
            var shell = Shell(terminal: RecordingTerminal())
            let line: StaticString = "poweroff"
            context.expectPowerOff()
            line.withUTF8Buffer { shell.run(line: ArraySlice($0)) }
        }
    }
}
