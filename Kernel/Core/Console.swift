/// Text output on the platform's serial port. Nothing here allocates, so
/// it works before the heap, in a panic, and in an interrupt: write
/// static strings and numbers piece by piece.
///
/// Each call writes in a critical section, so its text comes out whole
/// even when threads are preempted. A line made of several calls can mix
/// with another thread's.
enum Console {
    static func write(_ byte: UInt8) {
        withInterruptsDisabled {
            writeUnlocked(byte)
        }
    }

    static func write(_ text: StaticString) {
        withInterruptsDisabled {
            text.withUTF8Buffer { bytes in
                for byte in bytes {
                    writeUnlocked(byte)
                }
            }
        }
    }

    /// Writes `value` as `0x` and 16 hex digits, so addresses line up.
    static func write(hex value: UInt) {
        withInterruptsDisabled {
            formatHex(value) { writeUnlocked($0) }
        }
    }

    static func write(decimal value: UInt) {
        withInterruptsDisabled {
            formatDecimal(value) { writeUnlocked($0) }
        }
    }

    /// Writes `byte`, with a carriage return before a new line, which
    /// serial terminals need to go back to column 0. Interrupts must be
    /// disabled.
    private static func writeUnlocked(_ byte: UInt8) {
        if byte == UInt8(ascii: "\n") {
            Platform.write(UInt8(ascii: "\r"))
        }
        Platform.write(byte)
    }
}

/// Passes `value` to `output` one character at a time, as `0x` and 16
/// lowercase hex digits.
func formatHex(_ value: UInt, into output: (UInt8) -> Void) {
    output(UInt8(ascii: "0"))
    output(UInt8(ascii: "x"))
    for shift in stride(from: UInt.bitWidth - 4, through: 0, by: -4) {
        let digit = UInt8(truncatingIfNeeded: (value >> UInt(shift)) & 0xF)
        output(digit < 10 ? UInt8(ascii: "0") + digit : UInt8(ascii: "a") + digit - 10)
    }
}

/// Passes `value` to `output` one character at a time, in decimal with no
/// leading zeros.
func formatDecimal(_ value: UInt, into output: (UInt8) -> Void) {
    if value >= 10 {
        formatDecimal(value / 10, into: output)
    }
    output(UInt8(ascii: "0") + UInt8(truncatingIfNeeded: value % 10))
}

/// Embedded Swift's `print` writes through `putchar`, so route it to the
/// console. Only `print` of a string literal works without a heap.
@_cdecl("putchar")
func putchar(_ character: CInt) -> CInt {
    Console.write(UInt8(truncatingIfNeeded: character))
    return character
}
