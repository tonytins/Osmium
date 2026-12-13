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

    /// Writes `value` as `0x` and 16 hex digits, as the console does.
    mutating func write(hex value: UInt) {
        formatHex(value) { write($0) }
    }

    mutating func write(decimal value: UInt) {
        formatDecimal(value) { write($0) }
    }

    /// Writes `value` right-aligned in `width` columns.
    mutating func write(decimal value: UInt, width: Int) {
        var digits = 0
        formatDecimal(value) { _ in digits += 1 }
        for _ in digits..<max(width, digits) {
            write(UInt8(ascii: " "))
        }
        write(decimal: value)
    }

    /// Writes `value` with at least `digits` digits, padded with zeros.
    mutating func write(decimal value: UInt, zeroPaddedTo digits: Int) {
        var count = 0
        formatDecimal(value) { _ in count += 1 }
        for _ in count..<max(digits, count) {
            write(UInt8(ascii: "0"))
        }
        write(decimal: value)
    }

    /// Writes a size in bytes as MiB when it's a whole number of them,
    /// and as KiB otherwise, rounded up.
    mutating func write(size bytes: UInt) {
        let mebibyte: UInt = 1024 * 1024
        if bytes % mebibyte == 0 {
            write(decimal: bytes / mebibyte)
            write(" MiB")
        } else {
            write(decimal: bytes / 1024 + (bytes % 1024 == 0 ? 0 : 1))
            write(" KiB")
        }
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
