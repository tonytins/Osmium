import Foundation
import TestProtocol

/// Runs a QEMU command to the end, or until the timeout, and collects its
/// standard output and standard error together.
///
/// With `input`, QEMU's standard input is a pipe, and `input` is written to
/// it once the output has the line `InputCue` looks for, so the bytes reach
/// the serial port (`-serial stdio`) when the suite is ready for them. The
/// pipe stays open until QEMU exits. Without it, standard input is closed.
struct QEMURun {
    let output: String
    let timedOut: Bool

    init(command: [String], input: Data? = nil, timeout: Duration) throws {
        let process = Process()
        process.executableURL = try Self.findExecutable(command[0])
        process.arguments = Array(command.dropFirst())
        let inputPipe = input.map { _ in Pipe() }
        process.standardInput = inputPipe ?? FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        // A QEMU that exits before taking all the input would otherwise
        // stop osmium-test with SIGPIPE; the write fails instead.
        signal(SIGPIPE, SIG_IGN)
        try process.run()

        // QEMU exits normally on SIGTERM, so its exit status can't say
        // whether the timer stopped it. The timer records that instead.
        let timer = TimeoutFlag()
        let seconds = Double(timeout.components.seconds)
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            if process.isRunning {
                timer.set()
                process.terminate()
            }
        }

        // Read as it comes, to see the cue. The input is written on another
        // queue: QEMU takes it only as fast as the serial port does, and
        // this loop must keep reading meanwhile.
        var data = Data()
        var cue = InputCue()
        let reader = pipe.fileHandleForReading
        let written = DispatchGroup()
        while true {
            let chunk = reader.availableData
            if chunk.isEmpty {
                break
            }
            data.append(chunk)
            if let input, let inputPipe, cue.scan(chunk) {
                let writer = inputPipe.fileHandleForWriting
                DispatchQueue.global().async(group: written) {
                    try? writer.write(contentsOf: input)
                }
            }
        }
        process.waitUntilExit()
        // The write ends once QEMU has gone, with an error if it took less
        // than all of it.
        written.wait()
        try? inputPipe?.fileHandleForWriting.close()

        output = String(decoding: data, as: UTF8.self)
        timedOut = timer.isSet
    }

    struct ExecutableNotFound: Error, CustomStringConvertible {
        let name: String
        var description: String { "\(name) isn't an executable file or on PATH." }
    }

    /// Looks `name` up the way a shell would, so a missing QEMU is reported
    /// as one rather than as a suite that printed nothing.
    private static func findExecutable(_ name: String) throws -> URL {
        let fileManager = FileManager.default
        if name.contains("/") {
            guard fileManager.isExecutableFile(atPath: name) else {
                throw ExecutableNotFound(name: name)
            }
            return URL(fileURLWithPath: name)
        }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for directory in path.split(separator: ":") {
            let candidate = "\(directory)/\(name)"
            if fileManager.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        throw ExecutableNotFound(name: name)
    }
}

/// Set from the timer's queue and read on the main thread, so a lock guards
/// it. `Mutex` would need macOS 15.
private final class TimeoutFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() {
        lock.withLock { value = true }
    }

    var isSet: Bool {
        lock.withLock { value }
    }
}
