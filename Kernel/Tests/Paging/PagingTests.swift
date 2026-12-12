/// The page tables the boot sets up, and what they make possible.
enum Suite {
    static let name: StaticString = "Paging"

    static func run(_ run: inout TestRun) {
        #if arch(arm64)
        run.test("the MMU and caches are on") { context in
            // SCTLR_EL1 (Arm ARM D19.2.118).
            let control = arch_system_control()
            context.expect(control & (1 << 0) != 0, "M: the MMU is on")
            context.expect(control & (1 << 2) != 0, "C: the data cache is on")
            context.expect(control & (1 << 12) != 0, "I: the instruction cache is on")
            context.expect(control & (1 << 1) == 0, "A: unaligned accesses don't fault")
        }
        #endif

        run.test("unaligned loads and stores work") { context in
            let buffer = UnsafeMutableRawPointer(bitPattern: fixture_scratch_address())!
            for offset in 0..<16 {
                buffer.storeBytes(of: 0, toByteOffset: offset, as: UInt8.self)
            }
            buffer.storeBytes(of: 0x0807_0605_0403_0201, toByteOffset: 3, as: UInt64.self)
            context.expect(buffer.loadUnaligned(fromByteOffset: 3, as: UInt64.self) == 0x0807_0605_0403_0201, "the value reads back")
            context.expect(buffer.load(fromByteOffset: 2, as: UInt8.self) == 0, "the byte before is untouched")
            context.expect(buffer.load(fromByteOffset: 3, as: UInt8.self) == 0x01, "little-endian, first byte")
            context.expect(buffer.load(fromByteOffset: 10, as: UInt8.self) == 0x08, "little-endian, last byte")
            context.expect(buffer.load(fromByteOffset: 11, as: UInt8.self) == 0, "the byte after is untouched")
        }
    }
}
