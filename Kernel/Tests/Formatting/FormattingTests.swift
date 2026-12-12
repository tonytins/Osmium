/// The number formatting behind every address and size the kernel prints.
enum Suite {
    static let name: StaticString = "Formatting"

    static func run(_ run: inout TestRun) {
        run.test("hex pads to 16 digits") { context in
            context.expect(hex(0), equals: "0x0000000000000000", "zero")
            context.expect(hex(0x4008_0000), equals: "0x0000000040080000", "kernel load address")
        }
        run.test("hex uses lowercase digits") { context in
            context.expect(hex(0xABCD_EF01), equals: "0x00000000abcdef01", "mixed digits")
        }
        run.test("hex shows the full width") { context in
            context.expect(hex(UInt.max), equals: "0xffffffffffffffff", "largest value")
        }
        run.test("decimal has no leading zeros") { context in
            context.expect(decimal(0), equals: "0", "zero")
            context.expect(decimal(9), equals: "9", "one digit")
            context.expect(decimal(10), equals: "10", "two digits")
            context.expect(decimal(1_234_567_890), equals: "1234567890", "ten digits")
        }
        run.test("decimal shows the largest value") { context in
            context.expect(decimal(UInt.max), equals: "18446744073709551615", "largest value")
        }
    }

    private static func hex(_ value: UInt) -> TextCapture {
        var capture = TextCapture()
        formatHex(value) { capture.append($0) }
        return capture
    }

    private static func decimal(_ value: UInt) -> TextCapture {
        var capture = TextCapture()
        formatDecimal(value) { capture.append($0) }
        return capture
    }
}
