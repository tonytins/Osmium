import Testing
@testable import TestProtocol

/// Serial output recorded from real test kernels under QEMU, with the
/// `\r\n` line endings the kernel's console writes.
enum Recorded {
    static let formatting = """
        SUITE START Formatting\r
        TEST PASS hex pads to 16 digits\r
        TEST PASS hex uses lowercase digits\r
        TEST PASS hex shows the full width\r
        TEST PASS decimal has no leading zeros\r
        TEST PASS decimal shows the largest value\r
        SUITE DONE 5/5\r

        """

    static let trapsAarch64 = """
        SUITE START Traps\r
        SUITE EXPECT PANIC Swift runtime trap\r
        KERNEL PANIC: Swift runtime trap: a precondition, overflow, or bounds check failed\r
          at 0x000000004008168c\r
          ESR_EL1 0x00000000f2000001\r

        """

    static let faultsX86_64 = """
        SUITE START Faults\r
        SUITE EXPECT PANIC Page fault\r
        KERNEL PANIC: Page fault\r
          at 0x0000000000100a4b\r
          vector 14  error code 0x0000000000000000  CR2 0x0000008000000000\r

        """

    static let shellPowerOffX86_64 = """
        SUITE START ShellPowerOff\r
        SUITE EXPECT POWER OFF\r
        Powering off.\r

        """
}

@Test func `a suite where every test passes passes`() {
    let report = SuiteReport(output: Recorded.formatting)
    #expect(report.passed)
    #expect(report.suite == "Formatting")
    #expect(report.tests.count == 5)
    #expect(report.tests.first == .init(name: "hex pads to 16 digits", passed: true))
    #expect(report.done == .init(passed: 5, total: 5))
    #expect(report.problems.isEmpty)
}

@Test(arguments: [
    (Recorded.trapsAarch64, "Swift runtime trap: a precondition, overflow, or bounds check failed"),
    (Recorded.faultsX86_64, "Page fault"),
])
func `an expected panic passes and keeps its details`(output: String, message: String) {
    let report = SuiteReport(output: output)
    #expect(report.passed)
    #expect(report.panic?.message == message)
    #expect(report.panic?.details.count == 2)
    #expect(report.panic?.details.first?.hasPrefix("at 0x") == true)
}

@Test func `a failed test fails the suite and keeps its message`() {
    let output = """
        SUITE START Formatting
        TEST PASS hex pads to 16 digits
        TEST FAIL decimal has no leading zeros: ten digits (got "01234567890")
        SUITE DONE 1/2

        """
    let report = SuiteReport(output: output)
    #expect(!report.passed)
    #expect(report.problems.isEmpty)
    #expect(report.tests.last == .init(
        name: "decimal has no leading zeros",
        passed: false,
        message: "ten digits (got \"01234567890\")",
    ))
}

@Test func `lines the protocol doesn't know are ignored`() {
    let output = "SeaBIOS (version 1.17.0)\nBooting from ROM..\n" + Recorded.formatting + "QEMU: Terminated\n"
    #expect(SuiteReport(output: output).passed)
}

@Test func `output without a suite start means the kernel didn't run`() {
    let report = SuiteReport(output: "qemu-system-aarch64: -kernel nope.elf: could not load kernel\n")
    #expect(!report.passed)
    #expect(report.suite == nil)
    #expect(report.problems.count == 1)
}

@Test func `a suite that stops before suite done fails`() {
    let output = "SUITE START Formatting\nTEST PASS hex pads to 16 digits\n"
    let report = SuiteReport(output: output)
    #expect(!report.passed)
    #expect(report.problems == ["No SUITE DONE line: the suite didn't finish."])
}

@Test func `a timeout fails even complete output`() {
    let report = SuiteReport(output: Recorded.formatting, timedOut: true)
    #expect(!report.passed)
    #expect(report.problems.count == 1)
}

@Test func `an unexpected panic fails the suite`() {
    let output = """
        SUITE START Runtime
        TEST PASS memset fills only the given bytes
        KERNEL PANIC: Data abort
          at 0x0000000040081680

        """
    let report = SuiteReport(output: output)
    #expect(!report.passed)
    #expect(report.problems == ["Kernel panic: Data abort"])
}

@Test func `a different panic than expected fails the suite`() {
    let output = """
        SUITE START Traps
        SUITE EXPECT PANIC Swift runtime trap
        KERNEL PANIC: Invalid opcode

        """
    #expect(!SuiteReport(output: output).passed)
}

@Test func `finishing without the expected panic fails the suite`() {
    let output = """
        SUITE START Traps
        SUITE EXPECT PANIC Swift runtime trap
        TEST PASS a failed precondition panics
        SUITE DONE 1/1

        """
    #expect(!SuiteReport(output: output).passed)
}

@Test func `an expected power off passes without SUITE DONE`() {
    let report = SuiteReport(output: Recorded.shellPowerOffX86_64)
    #expect(report.passed)
    #expect(report.expectsPowerOff)
    #expect(report.done == nil)
    #expect(report.problems.isEmpty)
}

@Test func `a panic in place of the expected power off fails the suite`() {
    let output = """
        SUITE START ShellPowerOff
        SUITE EXPECT POWER OFF
        KERNEL PANIC: PSCI SYSTEM_OFF returned without powering off.

        """
    let report = SuiteReport(output: output)
    #expect(!report.passed)
    #expect(report.problems == ["Expected a power off, but the kernel panicked: PSCI SYSTEM_OFF returned without powering off."])
}

@Test func `finishing in place of the expected power off fails the suite`() {
    let output = """
        SUITE START ShellPowerOff
        SUITE EXPECT POWER OFF
        TEST PASS poweroff turns the machine off
        SUITE DONE 1/1

        """
    let report = SuiteReport(output: output)
    #expect(!report.passed)
    #expect(report.problems == ["Expected a power off, but the suite finished."])
}

@Test func `a machine that stays on when it should power off fails the suite`() {
    let report = SuiteReport(output: Recorded.shellPowerOffX86_64, timedOut: true)
    #expect(!report.passed)
    #expect(report.problems.contains("Expected a power off, but none came."))
}

@Test func `a failed test before the power off fails the suite`() {
    let output = """
        SUITE START ShellPowerOff
        TEST FAIL the shell starts: no prompt
        SUITE EXPECT POWER OFF

        """
    let report = SuiteReport(output: output)
    #expect(!report.passed)
    #expect(report.problems.isEmpty)
}

@Test func `expecting both a panic and a power off fails the suite`() {
    let output = """
        SUITE START ShellPowerOff
        SUITE EXPECT PANIC Page fault
        SUITE EXPECT POWER OFF
        KERNEL PANIC: Page fault

        """
    let report = SuiteReport(output: output)
    #expect(!report.passed)
    #expect(report.problems.count == 1)
}

@Test func `counts that disagree with the test lines fail the suite`() {
    let output = """
        SUITE START Formatting
        TEST PASS hex pads to 16 digits
        SUITE DONE 2/2

        """
    let report = SuiteReport(output: output)
    #expect(!report.passed)
    #expect(report.problems.count == 1)
}

@Test(arguments: ["SUITE DONE five/5", "SUITE DONE 6/5", "SUITE DONE 5", "SUITE DONE -1/5"])
func `unreadable counts fail the suite`(doneLine: String) {
    let output = "SUITE START Formatting\nTEST PASS hex pads to 16 digits\n\(doneLine)\n"
    let report = SuiteReport(output: output)
    #expect(!report.passed)
    #expect(report.problems.count == 1)
}

@Test func `a suite with no tests fails`() {
    #expect(!SuiteReport(output: "SUITE START Empty\nSUITE DONE 0/0\n").passed)
}

@Test func `a second suite start is reported`() {
    let output = "SUITE START Formatting\n" + Recorded.formatting
    let report = SuiteReport(output: output)
    #expect(!report.passed)
}

// MARK: - Input

enum WithInput {
    static let asksOnce = """
        SUITE START SerialInput\r
        SUITE WAITING FOR INPUT\r
        TEST PASS reads a line\r
        SUITE DONE 1/1\r

        """

    static let asksTwice = """
        SUITE START SerialInput\r
        SUITE WAITING FOR INPUT\r
        SUITE WAITING FOR INPUT\r
        TEST PASS reads a line\r
        SUITE DONE 1/1\r

        """
}

@Test func `a suite that asks once for the input it has passes`() {
    let report = SuiteReport(output: WithInput.asksOnce, hasInput: true)
    #expect(report.passed)
    #expect(report.inputRequests == 1)
}

@Test func `a suite that asks for input it doesn't have fails`() {
    let report = SuiteReport(output: WithInput.asksOnce)
    #expect(!report.passed)
    #expect(report.problems == ["The suite waited for input, but has no input file."])
}

@Test func `a suite with input it never asks for fails`() {
    let report = SuiteReport(output: Recorded.formatting, hasInput: true)
    #expect(!report.passed)
    #expect(report.problems == ["The suite has an input file, but never waited for input."])
}

@Test func `a suite that asks for input twice fails`() {
    let report = SuiteReport(output: WithInput.asksTwice, hasInput: true)
    #expect(!report.passed)
    #expect(report.problems == ["The suite waited for input 2 times, but the runner sends it once."])
}

@Test func `the cue is a whole line, in pieces or not`() {
    var cue = InputCue()
    let pieces = ["SUITE START SerialInput\r\nSUITE WAIT", "ING FOR INP", "UT\r\nTEST PASS x\r\n"]
    let found = pieces.map { cue.scan(Array($0.utf8)) }
    #expect(found == [false, false, true])
    #expect(cue.seen)
}

@Test func `the cue counts only the first time`() {
    var cue = InputCue()
    let found = (0..<2).map { _ in cue.scan(Array("SUITE WAITING FOR INPUT\n".utf8)) }
    #expect(found == [true, false])
}

@Test(arguments: [
    "SUITE WAITING FOR INPUT NOW\r\n",
    "SUITE WAITING FOR INPUT\rSUITE WAITING FOR INPUT\r\n",
    "  SUITE WAITING FOR INPUT\r\n",
    "SUITE WAITING FOR INPU\r\n",
    "SUITE WAITING FOR INPUT",
])
func `a line that only starts or ends like the cue isn't it`(output: String) {
    var cue = InputCue()
    let found = cue.scan(Array(output.utf8))
    #expect(!found)
    #expect(!cue.seen)
}
