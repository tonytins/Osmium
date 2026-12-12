/// The C library functions in Kernel/Runtime, which compiled Swift and C
/// call for copies and zeroing.
enum Suite {
    static let name: StaticString = "Runtime"

    static func run(_ run: inout TestRun) {
        run.test("memset fills only the given bytes") { context in
            var bytes: InlineArray<8, UInt8> = [1, 2, 3, 4, 5, 6, 7, 8]
            withUnsafeMutableBytes(of: &bytes) { buffer in
                _ = memset(buffer.baseAddress! + 2, 0xAA, 4)
            }
            context.expect(bytes[1] == 2 && bytes[6] == 7, "bytes outside the range changed")
            context.expect(bytes[2] == 0xAA && bytes[5] == 0xAA, "bytes inside the range weren't set")
        }
        run.test("memcpy copies every byte") { context in
            let source: InlineArray<8, UInt8> = [1, 2, 3, 4, 5, 6, 7, 8]
            var destination: InlineArray<8, UInt8> = .init(repeating: 0)
            withUnsafeBytes(of: source) { from in
                withUnsafeMutableBytes(of: &destination) { to in
                    _ = memcpy(to.baseAddress!, from.baseAddress!, 8)
                }
            }
            context.expect(destination[0] == 1 && destination[7] == 8, "copy is incomplete")
        }
        run.test("memmove handles overlap forward") { context in
            var bytes: InlineArray<8, UInt8> = [1, 2, 3, 4, 5, 6, 7, 8]
            withUnsafeMutableBytes(of: &bytes) { buffer in
                _ = memmove(buffer.baseAddress! + 2, buffer.baseAddress!, 6)
            }
            context.expect(bytes[2] == 1 && bytes[7] == 6, "overlapping copy to a higher address")
        }
        run.test("memmove handles overlap backward") { context in
            var bytes: InlineArray<8, UInt8> = [1, 2, 3, 4, 5, 6, 7, 8]
            withUnsafeMutableBytes(of: &bytes) { buffer in
                _ = memmove(buffer.baseAddress!, buffer.baseAddress! + 2, 6)
            }
            context.expect(bytes[0] == 3 && bytes[5] == 8, "overlapping copy to a lower address")
        }
        run.test("memcmp orders by the first difference") { context in
            let low: InlineArray<4, UInt8> = [1, 2, 3, 4]
            let high: InlineArray<4, UInt8> = [1, 2, 9, 0]
            withUnsafeBytes(of: low) { low in
                withUnsafeBytes(of: high) { high in
                    context.expect(memcmp(low.baseAddress!, high.baseAddress!, 4) < 0, "lower compared as higher")
                    context.expect(memcmp(high.baseAddress!, low.baseAddress!, 4) > 0, "higher compared as lower")
                    context.expect(memcmp(low.baseAddress!, low.baseAddress!, 4) == 0, "equal bytes compared unequal")
                    context.expect(memcmp(low.baseAddress!, high.baseAddress!, 2) == 0, "compared past the count")
                }
            }
        }
    }
}
