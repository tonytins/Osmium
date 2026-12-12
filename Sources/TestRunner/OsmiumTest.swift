import ArgumentParser
import Foundation
import TestProtocol

@main
struct OsmiumTest: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "osmium-test",
        abstract: "Boot one kernel test suite in QEMU and report its results.",
        discussion: """
            Everything after -- is the QEMU command line. It runs with stdin \
            closed, and its serial port must be its standard output \
            (-serial stdio). The suite's verdict comes from the serial output, \
            not from QEMU's exit status.

            Exit status: 0 when the suite passed, 1 when it failed, 2 when \
            QEMU couldn't start, and 64 for a wrong command line.
            """,
    )

    enum Format: String, ExpressibleByArgument, CaseIterable {
        case text
        case json
    }

    @Option(help: "Seconds to wait before stopping QEMU and failing the suite.")
    var timeout: Int = 60

    @Option(help: "text for people, or json for one JSON object per suite.")
    var format: Format = .text

    @Flag(help: "Show the serial output even when the suite passes.")
    var showOutput = false

    @Argument(parsing: .postTerminator, help: "The QEMU command line.")
    var command: [String] = []

    func validate() throws {
        guard timeout > 0 else {
            throw ValidationError("--timeout must be at least 1 second.")
        }
        guard !command.isEmpty else {
            throw ValidationError("Give the QEMU command after --.")
        }
    }

    func run() throws {
        let result: QEMURun
        do {
            result = try QEMURun(command: command, timeout: .seconds(timeout))
        } catch {
            FileHandle.standardError.write(Data("osmium-test: couldn't start QEMU: \(error)\n".utf8))
            throw ExitCode(2)
        }

        let report = SuiteReport(output: result.output, timedOut: result.timedOut)
        switch format {
        case .text:
            print(textReport(report, output: result.output))
        case .json:
            print(try jsonReport(report, output: result.output))
        }
        if !report.passed {
            throw ExitCode.failure
        }
    }

    private func textReport(_ report: SuiteReport, output: String) -> String {
        let suite = report.suite ?? "(unknown suite)"
        var lines: [String] = []

        if let expected = report.expectedPanic, report.passed {
            lines.append("PASS \(suite): panicked as expected (\(expected))")
        } else {
            let passedCount = report.tests.count(where: \.passed)
            let verdict = report.passed ? "PASS" : "FAIL"
            lines.append("\(verdict) \(suite): \(passedCount) of \(report.tests.count) tests passed")
        }
        for test in report.tests where !test.passed {
            lines.append("  failed: \(test.name): \(test.message ?? "")")
        }
        for problem in report.problems {
            lines.append("  \(problem)")
        }
        if !report.passed || showOutput {
            lines.append("  serial output:")
            for line in output.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
                lines.append("  | " + line)
            }
        }
        return lines.joined(separator: "\n")
    }

    private func jsonReport(_ report: SuiteReport, output: String) throws -> String {
        struct Entry: Encodable {
            var passed: Bool
            var report: SuiteReport
            var output: String
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(Entry(passed: report.passed, report: report, output: output))
        return String(decoding: data, as: UTF8.self)
    }
}
