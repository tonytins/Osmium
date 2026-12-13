/// A terminal for suites that drive the shell: it reads the serial port,
/// where `osmium-test` sends a suite's input, and keeps what the shell
/// writes for the suite to check, as well as writing it to the serial
/// port, where a failing suite's output shows it.
struct RecordingTerminal: Terminal {
    /// Everything written since the last `clear()`.
    private(set) var output: [UInt8] = []

    mutating func read() -> UInt8 {
        Console.read()
    }

    mutating func write(_ byte: UInt8) {
        output.append(byte)
        Console.write(byte)
    }

    mutating func clear() {
        output.removeAll()
    }

    /// Whether the output is exactly `text`.
    func outputIs(_ text: StaticString) -> Bool {
        text.withUTF8Buffer { output.elementsEqual($0) }
    }

    /// Whether the output contains `text`.
    func outputContains(_ text: StaticString) -> Bool {
        text.withUTF8Buffer { expected in
            guard expected.count <= output.count else {
                return expected.isEmpty
            }
            for start in 0...(output.count - expected.count)
            where output[start..<(start + expected.count)].elementsEqual(expected) {
                return true
            }
            return false
        }
    }
}
