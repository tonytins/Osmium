/// A command line on a terminal: it shows a prompt, reads a line, splits
/// it into words, and runs the command the first word names, from
/// `commands`. Commands are a table, as in Haiku's kernel debugger, so
/// adding one is adding an entry.
///
/// Lines are bytes, and command names ASCII, so the shell needs no
/// `String`. It runs in a thread of its own, and allocates its lines and
/// words on the heap.
struct Shell<T: Terminal> {
    var terminal: T

    /// What the shell shows before each line.
    static var prompt: StaticString { "osmium> " }

    /// The longest line it keeps, in bytes.
    static var lineCapacity: Int { 128 }

    init(terminal: T) {
        self.terminal = terminal
    }

    /// Reads and runs commands for good.
    mutating func run() -> Never {
        while true {
            runOneLine()
        }
    }

    /// Shows the prompt, reads one line, and runs it.
    mutating func runOneLine() {
        terminal.write(Self.prompt)
        let line = readLine()
        run(line: line[...])
    }

    /// Runs the command `line` names, with the rest of its words as its
    /// arguments. An empty line does nothing.
    mutating func run(line: ArraySlice<UInt8>) {
        let words = line.split(separator: UInt8(ascii: " "))
        guard let name = words.first else {
            return
        }
        guard let command = Self.commands.first(where: { matches(name, $0.name) }) else {
            terminal.write("Unknown command: ")
            terminal.write(bytes: name)
            terminal.write(". Type help for a list.\n")
            return
        }
        command.run(&self, Array(words.dropFirst()))
    }

    /// Reads a line, showing each byte as it's typed, since a serial
    /// terminal doesn't. Enter, sent as `\r` or `\n`, ends it. Other
    /// control bytes are left out, and bytes past `lineCapacity` dropped.
    private mutating func readLine() -> [UInt8] {
        var line: [UInt8] = []
        while true {
            let byte = terminal.read()
            if byte == UInt8(ascii: "\r") || byte == UInt8(ascii: "\n") {
                terminal.write(UInt8(ascii: "\n"))
                return line
            }
            guard byte >= 0x20, byte != 0x7F, line.count < Self.lineCapacity else {
                continue
            }
            line.append(byte)
            terminal.write(byte)
        }
    }
}

/// One command the shell runs.
struct ShellCommand<T: Terminal> {
    /// The word that runs it.
    let name: StaticString
    /// What it does, in one line, for `help`.
    let summary: StaticString
    /// Runs it, with the words after its name.
    let run: (inout Shell<T>, [ArraySlice<UInt8>]) -> Void
}

/// Whether `word` is exactly `text`.
func matches(_ word: ArraySlice<UInt8>, _ text: StaticString) -> Bool {
    text.withUTF8Buffer { bytes in
        word.elementsEqual(bytes)
    }
}
