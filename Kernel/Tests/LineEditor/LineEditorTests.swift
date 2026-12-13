/// The line editor builds a line from bytes as they're typed, and shows the
/// typing: characters as they are, erasing as backspace, a space, and
/// backspace again, and a full line as the bell. Each test types into an
/// editor of its own and checks the line and what was shown.
enum Suite {
    static let name: StaticString = "LineEditor"

    /// A terminal that keeps what's written and reads nothing.
    private struct Screen: Terminal {
        var shown: [UInt8] = []
        mutating func read() -> UInt8 { 0 }
        mutating func write(_ byte: UInt8) { shown.append(byte) }
    }

    /// What typing `bytes` into a fresh editor gives: every line Enter
    /// ended, the line still being typed, and what was shown.
    private static func type(_ bytes: [UInt8], capacity: Int = 128) -> (lines: [[UInt8]], line: [UInt8], shown: [UInt8]) {
        var editor = LineEditor(capacity: capacity)
        var screen = Screen()
        var lines: [[UInt8]] = []
        for byte in bytes {
            if let line = editor.take(byte, showingOn: &screen) {
                lines.append(line)
            }
        }
        return (lines, editor.line, screen.shown)
    }

    private static func bytes(_ text: StaticString) -> [UInt8] {
        text.withUTF8Buffer { Array($0) }
    }

    private static let erase: [UInt8] = [0x08, 0x20, 0x08]

    static func run(_ run: inout TestRun) {
        run.test("enter ends the line, and what's typed is shown") { context in
            let result = type(bytes("help\n"))
            context.expect(result.lines == [bytes("help")], "the line")
            context.expect(result.shown == bytes("help\n"), "shown as typed")
            context.expect(result.line.isEmpty, "a new line starts")
        }

        run.test("enter as a carriage return, a newline, or both, is one enter") { context in
            let result = type(bytes("a\rb\nc\r\nd\r\r\n"))
            context.expect(result.lines == [bytes("a"), bytes("b"), bytes("c"), bytes("d"), []], "one line each, and one empty")
            context.expect(result.shown == bytes("a\nb\nc\nd\n\n"), "a new line shown for each")
        }

        run.test("backspace removes the last character") { context in
            for backspace: UInt8 in [0x7F, 0x08] {
                let result = type(bytes("helo") + [backspace] + bytes("p"))
                context.expect(result.line == bytes("help"), "the o is gone")
                context.expect(result.shown == bytes("helo") + erase + bytes("p"), "erased on the screen")
            }
        }

        run.test("backspace on an empty line does nothing") { context in
            let result = type([0x7F, 0x08] + bytes("x"))
            context.expect(result.line == bytes("x"), "the line")
            context.expect(result.shown == bytes("x"), "nothing erased")
        }

        run.test("backspace removes a whole UTF-8 character") { context in
            // é is two bytes, € three, and 🚂 four.
            let result = type(bytes("aé€🚂") + [0x7F, 0x7F, 0x7F])
            context.expect(result.line == bytes("a"), "each character in one go")
            context.expect(result.shown == bytes("aé€🚂") + erase + erase + erase, "one column erased each")
        }

        run.test("ctrl-U clears the line") { context in
            let result = type(bytes("héllo") + [0x15] + bytes("ok"))
            context.expect(result.line == bytes("ok"), "the line")
            context.expect(result.shown == bytes("héllo") + Array([[UInt8]](repeating: erase, count: 5).joined()) + bytes("ok"), "five characters erased")
        }

        run.test("escape sequences are dropped whole") { context in
            let up: [UInt8] = [0x1B, 0x5B, 0x41]                       // ESC [ A
            let ctrlRight: [UInt8] = [0x1B, 0x5B, 0x31, 0x3B, 0x35, 0x43] // ESC [ 1 ; 5 C
            let f1: [UInt8] = [0x1B, 0x4F, 0x50]                        // ESC O P
            let altX: [UInt8] = [0x1B, 0x78]                            // ESC x
            let result = type(up + bytes("a") + ctrlRight + bytes("b") + f1 + bytes("c") + altX + bytes("d"))
            context.expect(result.line == bytes("abcd"), "only the letters")
            context.expect(result.shown == bytes("abcd"), "nothing else shown")
        }

        run.test("other control bytes are dropped") { context in
            let result = type([0x01, 0x03, 0x09, 0x00] + bytes("ok") + [0x07, 0x1F])
            context.expect(result.line == bytes("ok"), "only the letters")
            context.expect(result.shown == bytes("ok"), "nothing else shown")
        }

        run.test("a character that doesn't fit is dropped whole, with the bell") { context in
            let result = type(bytes("abc") + bytes("é") + bytes("d"), capacity: 4)
            context.expect(result.line == bytes("abcd"), "é needed two bytes, d one")
            context.expect(result.shown == bytes("abc") + [0x07] + bytes("d"), "the bell, then d")
            let full = type(bytes("abcd") + bytes("e"), capacity: 4)
            context.expect(full.line == bytes("abcd"), "a full line keeps its bytes")
            context.expect(full.shown == bytes("abcd") + [0x07], "the bell for e")
        }
    }
}
