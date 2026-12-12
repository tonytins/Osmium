import Foundation

/// Runs a QEMU command to the end, or until the timeout, and collects its
/// standard output and standard error together.
struct QEMURun {
    let output: String
    let timedOut: Bool

    init(command: [String], timeout: Duration) throws {
        let process = Process()
        process.executableURL = try Self.findExecutable(command[0])
        process.arguments = Array(command.dropFirst())
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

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

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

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
