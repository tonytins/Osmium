/// Text output on the platform's serial port. Nothing here allocates, since
/// the kernel has no heap: write static strings and numbers piece by piece.
enum Console {
    static func write(_ byte: UInt8) {
        // Serial terminals need a carriage return to go back to column 0.
        if byte == UInt8(ascii: "\n") {
            Platform.write(UInt8(ascii: "\r"))
        }
        Platform.write(byte)
    }

    static func write(_ text: StaticString) {
        text.withUTF8Buffer { bytes in
            for byte in bytes {
                write(byte)
            }
        }
    }

    /// Writes `value` as `0x` and 16 hex digits, so addresses line up.
    static func write(hex value: UInt) {
        write("0x")
        for shift in stride(from: UInt.bitWidth - 4, through: 0, by: -4) {
            let digit = UInt8(truncatingIfNeeded: (value >> UInt(shift)) & 0xF)
            write(digit < 10 ? UInt8(ascii: "0") + digit : UInt8(ascii: "a") + digit - 10)
        }
    }

    static func write(decimal value: UInt) {
        if value >= 10 {
            write(decimal: value / 10)
        }
        write(UInt8(ascii: "0") + UInt8(truncatingIfNeeded: value % 10))
    }
}

/// Embedded Swift's `print` writes through `putchar`, so route it to the
/// console. Only `print` of a string literal works without a heap.
@_cdecl("putchar")
func putchar(_ character: CInt) -> CInt {
    Console.write(UInt8(truncatingIfNeeded: character))
    return character
}
