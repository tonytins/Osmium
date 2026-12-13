/// Where a shell reads what's typed and writes what it shows: the serial
/// port for now, and the screen and keyboard once there are some. The
/// shell is generic over it, so which terminal is picked when the kernel
/// is built, with no runtime dispatch.
protocol Terminal {
    /// The next byte typed, blocking the thread until there is one.
    mutating func read() -> UInt8
    /// Shows `byte`. A `\n` starts a new line.
    mutating func write(_ byte: UInt8)
}

extension Terminal {
    mutating func write(_ text: StaticString) {
        text.withUTF8Buffer { bytes in
            for byte in bytes {
                write(byte)
            }
        }
    }

    mutating func write<Bytes: Sequence<UInt8>>(bytes: Bytes) {
        for byte in bytes {
            write(byte)
        }
    }

    mutating func write(decimal value: UInt) {
        formatDecimal(value) { write($0) }
    }

    /// Writes `text`, then spaces up to `width` bytes.
    mutating func write(_ text: StaticString, paddedTo width: Int) {
        write(text)
        for _ in text.utf8CodeUnitCount..<max(width, text.utf8CodeUnitCount) {
            write(UInt8(ascii: " "))
        }
    }
}

/// The serial port, through the console: what arrives in its input queue,
/// and its output, where `\n` becomes `\r\n`.
struct SerialTerminal: Terminal {
    mutating func read() -> UInt8 {
        Console.read()
    }

    mutating func write(_ byte: UInt8) {
        Console.write(byte)
    }
}
