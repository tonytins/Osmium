import Synchronization

/// Text on the platform's serial port. Writing allocates nothing, so it
/// works before the heap, in a panic, and in an interrupt: write static
/// strings and numbers piece by piece.
///
/// Each call writes holding the output lock, so its text comes out whole
/// even when threads are preempted, or write from another core. A line
/// made of several calls can mix with another thread's. A panic writes
/// without the lock, which whatever panicked may hold.
///
/// What arrives on the port is kept, byte for byte, in a queue that
/// `read()` takes from. The UART's interrupt handler hands each byte to
/// `received(_:)`.
enum Console {
    /// How many received bytes can wait to be read.
    static let inputCapacity = 256

    /// The received bytes, until a thread reads them. Made by
    /// `prepareInput()`, since making it allocates and the interrupt
    /// handler that adds to it mustn't.
    nonisolated(unsafe) private static let input = BoundedQueue<256, UInt8>()

    /// Held while writing, so one call's text comes out whole.
    private static let outputLock = SpinLock()

    /// How many received bytes were dropped because `inputCapacity` bytes
    /// were already waiting. An atomic, since any core's interrupt handler
    /// may count one.
    private static let dropped = Atomic<UInt>(0)

    /// How many received bytes were dropped because `inputCapacity`
    /// bytes were already waiting.
    static var droppedInput: UInt {
        dropped.load(ordering: .relaxed)
    }

    /// Makes the input queue. `kmain` calls it once the heap works, before
    /// interrupts are on.
    static func prepareInput() {
        _ = input
    }

    /// Keeps `byte`, received on the serial port, for `read()`, or drops it
    /// and counts it in `droppedInput` if `inputCapacity` bytes are
    /// already waiting. Never blocks or allocates, so the UART's
    /// interrupt handler can call it.
    static func received(_ byte: UInt8) {
        if !input.add(byte) {
            dropped.wrappingAdd(1, ordering: .relaxed)
        }
    }

    /// The oldest byte received and not yet read, blocking the running
    /// thread until one arrives. Bytes come as the port sent them: no
    /// echo, and no line editing.
    static func read() -> UInt8 {
        input.take()
    }

    /// How many received bytes are waiting to be read.
    static var waitingInput: Int {
        input.count
    }

    static func write(_ byte: UInt8) {
        withOutputLock {
            writeUnlocked(byte)
        }
    }

    static func write(_ text: StaticString) {
        withOutputLock {
            text.withUTF8Buffer { bytes in
                for byte in bytes {
                    writeUnlocked(byte)
                }
            }
        }
    }

    /// Writes `value` as `0x` and 16 hex digits, so addresses line up.
    static func write(hex value: UInt) {
        withOutputLock {
            formatHex(value) { writeUnlocked($0) }
        }
    }

    static func write(decimal value: UInt) {
        withOutputLock {
            formatDecimal(value) { writeUnlocked($0) }
        }
    }

    /// Runs `body` holding the output lock, or, during a panic, with
    /// interrupts disabled and without it.
    private static func withOutputLock(_ body: () -> Void) {
        if isPanicking {
            body()
        } else {
            outputLock.withLock(body)
        }
    }

    /// Writes `byte`, with a carriage return before a new line, which
    /// serial terminals need to go back to column 0. The output lock must
    /// be held, or a panic in progress.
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
