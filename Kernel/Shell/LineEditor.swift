/// Builds a line from bytes as they're typed, and shows the typing on a
/// terminal, since a serial terminal shows nothing itself. It handles:
///
/// - Enter, sent as `\r`, `\n`, or `\r\n`, which ends the line.
/// - Backspace, sent as DEL (0x7F) or BS (0x08), which removes the last
///   character, all of its UTF-8 bytes.
/// - Ctrl-U (0x15), which clears the line.
/// - Escape sequences, such as the arrow keys' `ESC [ A`, which are read
///   and dropped, so they don't put stray bytes in the line.
///
/// Other control bytes are dropped. A character that doesn't fit in
/// `capacity` bytes is dropped whole, and rings the terminal's bell.
/// Erasing assumes each character takes one column, which isn't so for
/// wide characters such as most CJK ones.
struct LineEditor {
    /// The most bytes a line holds.
    let capacity: Int

    /// The line so far.
    private(set) var line: [UInt8] = []

    /// Where it is in an escape sequence.
    private var escape = EscapeState.none
    /// Whether the last byte was a `\r`, so a `\n` straight after it is
    /// part of the same Enter.
    private var afterCarriageReturn = false
    /// Whether the character being typed didn't fit, so its remaining
    /// UTF-8 bytes are dropped too.
    private var droppingCharacter = false

    private enum EscapeState {
        case none
        /// After ESC.
        case started
        /// In a control sequence, `ESC [`, until its final byte, 0x40 to
        /// 0x7E (ECMA-48, section 5.4).
        case controlSequence
        /// After `ESC O`, which a single byte ends, as F1 to F4 send.
        case singleShift
    }

    init(capacity: Int) {
        self.capacity = capacity
    }

    /// Takes the next byte typed, showing its effect on `terminal`, and
    /// returns the line once Enter ends it, starting a new one.
    mutating func take<T: Terminal>(_ byte: UInt8, showingOn terminal: inout T) -> [UInt8]? {
        let followsCarriageReturn = afterCarriageReturn
        afterCarriageReturn = false

        switch escape {
        case .started:
            escape = byte == UInt8(ascii: "[") ? .controlSequence : byte == UInt8(ascii: "O") ? .singleShift : .none
            return nil
        case .controlSequence:
            if (0x40...0x7E).contains(byte) {
                escape = .none
            }
            return nil
        case .singleShift:
            escape = .none
            return nil
        case .none:
            break
        }

        switch byte {
        case UInt8(ascii: "\r"), UInt8(ascii: "\n"):
            if byte == UInt8(ascii: "\n"), followsCarriageReturn {
                return nil
            }
            afterCarriageReturn = byte == UInt8(ascii: "\r")
            terminal.write(UInt8(ascii: "\n"))
            droppingCharacter = false
            defer { line = [] }
            return line
        case 0x7F, 0x08:
            droppingCharacter = false
            if removeLastCharacter() {
                erase(on: &terminal)
            }
        case 0x15:
            droppingCharacter = false
            while removeLastCharacter() {
                erase(on: &terminal)
            }
        case 0x1B:
            droppingCharacter = false
            escape = .started
        case 0x80...0xBF:
            // A UTF-8 continuation byte belongs to the character before.
            guard !droppingCharacter, line.count < capacity else {
                return nil
            }
            line.append(byte)
            terminal.write(byte)
        case 0x20...0x7E, 0xC0...0xFF:
            droppingCharacter = false
            guard line.count + Self.characterLength(leadingWith: byte) <= capacity else {
                droppingCharacter = true
                terminal.write(0x07)
                return nil
            }
            line.append(byte)
            terminal.write(byte)
        default:
            break
        }
        return nil
    }

    /// How many bytes the UTF-8 character starting with `byte` takes.
    private static func characterLength(leadingWith byte: UInt8) -> Int {
        switch byte {
        case 0xF0...: 4
        case 0xE0...: 3
        case 0xC0...: 2
        default: 1
        }
    }

    /// Removes the last character, all its bytes, and returns whether
    /// there was one.
    private mutating func removeLastCharacter() -> Bool {
        guard !line.isEmpty else {
            return false
        }
        while let last = line.popLast(), last & 0xC0 == 0x80, !line.isEmpty {}
        return true
    }

    /// Moves back a column, blanks it, and moves back again.
    private func erase<T: Terminal>(on terminal: inout T) {
        terminal.write(0x08)
        terminal.write(UInt8(ascii: " "))
        terminal.write(0x08)
    }
}
