/// Watches a test kernel's serial output, as it arrives in pieces, for the
/// line that says the suite is ready for its input, `SUITE WAITING FOR
/// INPUT`, so the runner can send it then and not before: a byte sent
/// before the kernel can receive it may be lost.
///
/// It works on bytes rather than text, since a piece can end in the middle
/// of a character. Only a whole line counts, with or without the `\r` the
/// kernel puts before each `\n`.
public struct InputCue: Sendable {
    /// The line a suite writes, through `context.askForInput()`.
    public static let line = "SUITE WAITING FOR INPUT"

    /// Whether the line has arrived.
    public private(set) var seen = false

    private var partial: [UInt8] = []
    /// Whether the line being read is already too long to be the cue.
    private var tooLong = false

    public init() {}

    /// Reads the next piece of output, and returns true if it completes
    /// the cue for the first time.
    public mutating func scan(_ bytes: some Sequence<UInt8>) -> Bool {
        guard !seen else {
            return false
        }
        let longest = Self.line.utf8.count + 1
        for byte in bytes {
            guard byte == UInt8(ascii: "\n") else {
                if partial.count < longest {
                    partial.append(byte)
                } else {
                    tooLong = true
                }
                continue
            }
            if partial.last == UInt8(ascii: "\r") {
                partial.removeLast()
            }
            let matches = !tooLong && partial.elementsEqual(Self.line.utf8)
            partial.removeAll(keepingCapacity: true)
            tooLong = false
            if matches {
                seen = true
                return true
            }
        }
        return false
    }
}
