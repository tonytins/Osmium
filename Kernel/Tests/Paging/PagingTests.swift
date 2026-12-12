/// The page tables the boot sets up, and the RAM `mapMemory` adds beyond
/// them. This suite boots with 5000 MiB (its qemu-flags file), so RAM goes
/// past the boot map on both architectures, and past the PCI hole on
/// x86_64.
enum Suite {
    static let name: StaticString = "Paging"

    private static let mebibyte: UInt = 0x10_0000
    private static let gibibyte: UInt = 0x4000_0000
    private static let bootMap: Range<UInt> = 0x4000_0000..<0x8000_0000
    private static let limit: UInt = 0x4_0000_0000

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

        run.test("RAM inside the boot map needs no mapping") { context in
            let mapping = split(MemoryRange(start: 0x4000_0000, size: 128 * mebibyte), bootMap: bootMap, limit: limit)
            context.expect(mapping.alreadyMapped == MemoryRange(start: 0x4000_0000, size: 128 * mebibyte), "all of it is mapped")
            context.expect(mapping.toMap == nil, "nothing to map")
        }
        run.test("RAM across the boot map's end splits where it ends") { context in
            let mapping = split(MemoryRange(start: 0x4000_0000, size: 2 * gibibyte), bootMap: bootMap, limit: limit)
            context.expect(mapping.alreadyMapped == MemoryRange(start: 0x4000_0000, size: gibibyte), "the boot map's part")
            context.expect(mapping.toMap == MemoryRange(start: 0x8000_0000, size: gibibyte), "the rest")
        }
        run.test("RAM to map shrinks to whole 2 MiB pages") { context in
            let mapping = split(MemoryRange(start: 0x1_0000_1000, size: 6 * mebibyte), bootMap: bootMap, limit: limit)
            context.expect(mapping.alreadyMapped == nil, "none of it is in the boot map")
            context.expect(mapping.toMap == MemoryRange(start: 0x1_0020_0000, size: 4 * mebibyte), "the whole pages inside")
            let small = split(MemoryRange(start: 0x1_0000_1000, size: 2 * mebibyte), bootMap: bootMap, limit: limit)
            context.expect(small.toMap == nil, "less than a whole 2 MiB page is nothing")
        }
        run.test("RAM stops at the limit") { context in
            let mapping = split(MemoryRange(start: 0x3_C000_0000, size: 2 * gibibyte), bootMap: bootMap, limit: limit)
            context.expect(mapping.toMap == MemoryRange(start: 0x3_C000_0000, size: gibibyte), "up to the limit")
            let above = split(MemoryRange(start: limit, size: gibibyte), bootMap: bootMap, limit: limit)
            context.expect(above.alreadyMapped == nil && above.toMap == nil, "nothing above it")
        }
        run.test("RAM below the boot map isn't reachable") { context in
            // On aarch64, devices are below the boot map's RAM.
            let mapping = split(MemoryRange(start: 0x1000_0000, size: 0x4000_0000), bootMap: bootMap, limit: limit)
            context.expect(mapping.alreadyMapped == MemoryRange(start: 0x4000_0000, size: 0x1000_0000), "only the part inside")
            context.expect(mapping.toMap == nil, "nothing to map")
        }

        run.test("this boot reaches all its RAM but partial 2 MiB pages") { context in
            let ram = context.memory.ram
            context.expect(ram.totalSize >= 4900 * mebibyte, "qemu-flags gave the suite 5000 MiB")
            context.expect(context.reachable.count == ram.count, "every RAM range is reachable")
            // Each range can lose less than 2 MiB at its end, where it stops
            // inside a 2 MiB page beyond the boot map.
            context.expect(
                ram.totalSize - context.reachable.totalSize < largePageSize * UInt(ram.count),
                "nothing more than partial pages is lost",
            )
        }
        run.test("every usable range can be written") { context in
            let usable = findUsableMemory(context.memory, reachable: context.reachable)
            for index in 0..<usable.count {
                let range = usable[index]
                // The first and last words, and one in each GiB between.
                var address = range.start
                while address < range.end {
                    context.expect(writes(at: address), "a word at the start of the range or of a GiB")
                    address = (address / gibibyte + 1) * gibibyte
                }
                context.expect(writes(at: range.end - 4), "the last word")
            }
        }
        run.test("whole GiBs take no page tables on aarch64") { context in
            #if arch(arm64)
            // RAM ends at 0x178800000: 1 GiB blocks to 0x140000000, then
            // one level 2 table for the last, partial GiB.
            context.expect(pageTablePool.remaining == 3, "one of the four tables is used")
            #else
            // Page directories for GiB 1 (RAM below the PCI hole), 3 (the
            // local APIC), and 4 to 6 (RAM above 4 GiB).
            context.expect(pageTablePool.remaining == 10, "five of the fifteen directories are used")
            #endif
        }

        #if arch(x86_64)
        run.test("the local APIC is mapped") { context in
            guard let apic = Platform.localAPIC else {
                context.expect(false, "QEMU's CPU has an APIC above the boot map")
                return
            }
            context.expect(apic == 0xFEE0_0000, "at the usual address")
            // The version register, at offset 0x30, has the version in
            // bits 7:0: 0x10 to 0x15 for an APIC built into the CPU (Intel
            // SDM Vol. 3A, section 11.4.8).
            let version = mmio_read32(apic + 0x30) & 0xFF
            context.expect(version >= 0x10 && version <= 0x15, "the version register reads like an APIC")
        }
        #endif
    }

    /// Whether a word at `address` takes a value and gives it back. The
    /// accesses are volatile, so the compiler can't fold them away, and
    /// the old value goes back, since the page allocator may keep its
    /// records there. An unmapped address faults instead.
    private static func writes(at address: UInt) -> Bool {
        let old = mmio_read32(address)
        mmio_write32(address, ~old)
        let readBack = mmio_read32(address)
        mmio_write32(address, old)
        return readBack == ~old
    }
}
