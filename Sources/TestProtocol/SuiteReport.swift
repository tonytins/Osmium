/// What a test kernel reported on its serial port, and whether that adds up
/// to a passing suite.
///
/// The kernel's side of the protocol is in `Kernel/Testing/Testing.swift`.
/// Each line is one of:
///
///     SUITE START <suite>
///     TEST PASS <test>
///     TEST FAIL <test>: <message>
///     SUITE EXPECT PANIC <message prefix>
///     SUITE EXPECT POWER OFF
///     SUITE WAITING FOR INPUT
///     SUITE DONE <passed>/<total>
///     KERNEL PANIC: <message>
///
/// followed, for a panic, by detail lines indented with two spaces. Any
/// other line is ignored, so firmware or debug output can't break a run.
public struct SuiteReport: Codable, Equatable, Sendable {
    /// The suite's name, from `SUITE START`, or `nil` if the kernel never
    /// got that far.
    public var suite: String?
    public var tests: [TestResult] = []
    /// The panic message prefix announced with `SUITE EXPECT PANIC`.
    public var expectedPanic: String?
    /// Whether the suite announced with `SUITE EXPECT POWER OFF` that it
    /// ends by turning the machine off, so QEMU exits with no `SUITE DONE`.
    public var expectsPowerOff = false
    /// How many times the suite wrote `SUITE WAITING FOR INPUT`, which
    /// tells the runner to send its input.
    public var inputRequests = 0
    /// The message from `KERNEL PANIC:`, and the detail lines after it.
    public var panic: Panic?
    /// The counts from `SUITE DONE`.
    public var done: Counts?
    /// Reasons the suite failed other than a failed test, such as a missing
    /// `SUITE DONE` or an unexpected panic. Empty for a passing suite.
    public var problems: [String] = []

    public var passed: Bool {
        problems.isEmpty && tests.allSatisfy(\.passed)
    }

    public struct TestResult: Codable, Equatable, Sendable {
        public var name: String
        public var passed: Bool
        /// Why the test failed; `nil` when it passed.
        public var message: String?

        public init(name: String, passed: Bool, message: String? = nil) {
            self.name = name
            self.passed = passed
            self.message = message
        }
    }

    public struct Panic: Codable, Equatable, Sendable {
        public var message: String
        public var details: [String]

        public init(message: String, details: [String] = []) {
            self.message = message
            self.details = details
        }
    }

    public struct Counts: Codable, Equatable, Sendable {
        public var passed: Int
        public var total: Int

        public init(passed: Int, total: Int) {
            self.passed = passed
            self.total = total
        }
    }

    /// Reads a test kernel's serial output. `timedOut` says the runner had to
    /// stop QEMU, which fails the suite whatever the output says, and
    /// `hasInput` that the suite has input for the runner to send.
    public init(output: String, timedOut: Bool = false, hasInput: Bool = false) {
        var readingPanicDetails = false

        // The kernel ends lines with "\r\n", which Swift treats as one
        // Character, so split on any newline rather than on "\n".
        for line in output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {

            if readingPanicDetails, line.hasPrefix("  ") {
                panic?.details.append(String(line.dropFirst(2)))
                continue
            }
            readingPanicDetails = false

            if let name = line.removingPrefix("SUITE START ") {
                if suite != nil {
                    problems.append("The kernel started a second suite, \(name); it may have restarted.")
                }
                suite = String(name)
            } else if let name = line.removingPrefix("TEST PASS ") {
                tests.append(TestResult(name: String(name), passed: true))
            } else if let rest = line.removingPrefix("TEST FAIL ") {
                tests.append(Self.failedTest(from: rest))
            } else if let prefix = line.removingPrefix("SUITE EXPECT PANIC ") {
                expectedPanic = String(prefix)
            } else if line == "SUITE EXPECT POWER OFF" {
                expectsPowerOff = true
            } else if line == InputCue.line {
                inputRequests += 1
            } else if let counts = line.removingPrefix("SUITE DONE ") {
                done = Self.counts(from: counts)
                if done == nil {
                    problems.append("Couldn't read the counts in \"\(line)\".")
                }
            } else if let message = line.removingPrefix("KERNEL PANIC: ") {
                if panic == nil {
                    panic = Panic(message: String(message))
                    readingPanicDetails = true
                }
            }
        }

        checkInput(hasInput: hasInput)
        checkOutcome(timedOut: timedOut)
    }

    /// The runner sends a suite's input once, when the suite asks, so a
    /// suite must ask exactly once if it has input, and never if not.
    private mutating func checkInput(hasInput: Bool) {
        if inputRequests > 0, !hasInput {
            problems.append("The suite waited for input, but has no input file.")
        }
        if inputRequests > 1 {
            problems.append("The suite waited for input \(inputRequests) times, but the runner sends it once.")
        }
        if hasInput, inputRequests == 0 {
            problems.append("The suite has an input file, but never waited for input.")
        }
    }

    private static func failedTest(from rest: Substring) -> TestResult {
        guard let colon = rest.firstRange(of: ": ") else {
            return TestResult(name: String(rest), passed: false, message: "No message.")
        }
        return TestResult(
            name: String(rest[..<colon.lowerBound]),
            passed: false,
            message: String(rest[colon.upperBound...]),
        )
    }

    private static func counts(from text: Substring) -> Counts? {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let passed = Int(parts[0]), let total = Int(parts[1]),
              passed >= 0, passed <= total else {
            return nil
        }
        return Counts(passed: passed, total: total)
    }

    private mutating func checkOutcome(timedOut: Bool) {
        if timedOut {
            problems.append("QEMU didn't stop before the timeout, so the kernel hung or never exited.")
        }
        guard suite != nil else {
            problems.append("No SUITE START line: the kernel didn't boot, or isn't a test kernel.")
            return
        }

        if let expectedPanic, expectsPowerOff {
            problems.append("The suite expected both a panic starting with \"\(expectedPanic)\" and a power off, but only one can end it.")
        } else if let expectedPanic {
            checkExpectedPanic(expectedPanic)
        } else if expectsPowerOff {
            checkExpectedPowerOff(timedOut: timedOut)
        } else {
            checkCompletedRun()
        }
    }

    private mutating func checkExpectedPanic(_ expected: String) {
        guard let panic else {
            if done != nil {
                problems.append("Expected a panic starting with \"\(expected)\", but the suite finished.")
            } else {
                problems.append("Expected a panic starting with \"\(expected)\", but none came.")
            }
            return
        }
        if !panic.message.hasPrefix(expected) {
            problems.append("Expected a panic starting with \"\(expected)\", but got \"\(panic.message)\".")
        }
    }

    /// QEMU exiting on its own, with no panic and no `SUITE DONE`, is the
    /// power off. The output can't tell it from another way out of QEMU,
    /// such as a triple fault with `-no-reboot`, so a pass shows only that
    /// the suite got as far as announcing it, and QEMU then stopped.
    private mutating func checkExpectedPowerOff(timedOut: Bool) {
        if let panic {
            problems.append("Expected a power off, but the kernel panicked: \(panic.message)")
        } else if done != nil {
            problems.append("Expected a power off, but the suite finished.")
        } else if timedOut {
            problems.append("Expected a power off, but none came.")
        }
    }

    private mutating func checkCompletedRun() {
        if let panic {
            problems.append("Kernel panic: \(panic.message)")
            return
        }
        guard let done else {
            if !problems.contains(where: { $0.hasPrefix("Couldn't read the counts") }) {
                problems.append("No SUITE DONE line: the suite didn't finish.")
            }
            return
        }
        let passedCount = tests.count(where: \.passed)
        if done.total != tests.count || done.passed != passedCount {
            problems.append(
                "SUITE DONE says \(done.passed)/\(done.total), but the kernel reported \(passedCount) of \(tests.count) tests passing."
            )
        }
        if tests.isEmpty {
            problems.append("The suite ran no tests.")
        }
    }
}

extension Substring {
    fileprivate func removingPrefix(_ prefix: String) -> Substring? {
        hasPrefix(prefix) ? dropFirst(prefix.count) : nil
    }
}
