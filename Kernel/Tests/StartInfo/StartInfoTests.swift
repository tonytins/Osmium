/// The PVH start_info reader, on QEMU's own start_info and memory map and
/// on copies of them with one thing changed.
enum Suite {
    static let name: StaticString = "StartInfo"

    // hvm_start_info field offsets, from Xen's start_info.h.
    private static let versionOffset = 4
    private static let memoryMapAddressOffset = 40
    private static let memoryMapCountOffset = 48
    private static let startInfoSize = 56
    private static let entrySize = 24

    static func run(_ run: inout TestRun) {
        #if arch(x86_64)
        run.test("the boot's start_info gives QEMU's memory") { context in
            // arch.mk boots QEMU with -m 128M. The firmware keeps some of it,
            // and how much depends on QEMU's version, so check the kernel is
            // in RAM and the total is close to 128 MiB.
            let memory = context.memory.ram
            var holdsKernel = false
            for index in 0..<memory.count
            where memory[index].start <= kernel_image_start() && kernel_image_end() <= memory[index].end {
                holdsKernel = true
            }
            context.expect(holdsKernel, "a RAM range holds the kernel image")
            context.expect(memory.totalSize <= 128 * 1024 * 1024, "no more than 128 MiB")
            context.expect(memory.totalSize >= 120 * 1024 * 1024, "at least 120 MiB")
        }
        #endif

        run.test("reads the RAM in QEMU's memory map") { context in
            let memory = try? StartInfo.memory(at: fixture_pvh_start_info_address(), readable: fixtureRange()).ram
            context.expect(memory?.count == 2, "two RAM ranges of nine entries")
            context.expect(memory?[0] == MemoryRange(start: 0, size: 0x9_FC00), "below the EBDA")
            context.expect(memory?[1] == MemoryRange(start: 0x10_0000, size: 0x7ED_F000), "from 1 MiB up")
        }
        run.test("reserves start_info and its memory map") { context in
            let address = fixture_pvh_start_info_address()
            let reserved = try? StartInfo.memory(at: address, readable: fixtureRange()).reserved
            context.expect(reserved?.count == 2, "two reservations")
            context.expect(reserved?[0].range == MemoryRange(start: address, size: 56), "start_info")
            context.expect(reserved?[1].range == MemoryRange(start: address + 56, size: 9 * 24), "the memory map")
        }
        run.test("reads a newer version") { context in
            // Versions after 1 only add fields at the end.
            let copy = changedStartInfo { info, _ in put32(info, at: versionOffset, 2) }
            context.expect(error(reading: copy) == nil, "version 2")
        }
        run.test("leaves out RAM of size zero") { context in
            let copy = changedStartInfo { _, table in put64(table, at: 8, 0) }
            let memory = try? StartInfo.memory(at: copy.address, readable: copy.readable).ram
            context.expect(memory?.count == 1, "only the range from 1 MiB")
        }
        run.test("a range can end at the top of the address space") { context in
            let copy = changedStartInfo { _, table in
                put64(table, at: 0, UInt64(UInt.max) - 0x1000)
                put64(table, at: 8, 0x1000)
            }
            let memory = try? StartInfo.memory(at: copy.address, readable: copy.readable).ram
            context.expect(memory?[0].end == UInt.max, "end is UInt.max")
        }

        run.test("refuses a missing start_info") { context in
            context.expect(error(at: 0, readable: 0..<UInt.max) == .missing, "address zero")
        }
        run.test("refuses a start_info it can't reach") { context in
            let start = fixture_pvh_start_info_address()
            context.expect(error(at: start, readable: (start + 8)..<UInt.max) == .outOfReach, "before the readable memory")
            context.expect(error(at: start, readable: 0..<(start + 55)) == .outOfReach, "ends past the readable memory")
            context.expect(error(at: UInt.max - 8, readable: 0..<UInt.max) == .outOfReach, "runs past the address space")
        }
        run.test("refuses a memory map it can't reach") { context in
            let start = fixture_pvh_start_info_address()
            let end = start + UInt(fixture_pvh_start_info_size())
            context.expect(error(at: start, readable: start..<(end - 1)) == .memoryMapOutOfReach, "one byte short")
            let huge = changedStartInfo { info, _ in put32(info, at: memoryMapCountOffset, UInt32.max) }
            context.expect(error(reading: huge) == .memoryMapOutOfReach, "4 billion entries")
        }
        run.test("refuses a bad magic number") { context in
            let copy = changedStartInfo { info, _ in put32(info, at: 0, 0x336E_C579) }
            context.expect(error(reading: copy) == .badMagic, "magic number")
        }
        run.test("refuses a start_info with no memory map") { context in
            let version0 = changedStartInfo { info, _ in put32(info, at: versionOffset, 0) }
            context.expect(error(reading: version0) == .noMemoryMap, "version 0")
            let empty = changedStartInfo { info, _ in put32(info, at: memoryMapCountOffset, 0) }
            context.expect(error(reading: empty) == .noMemoryMap, "no entries")
            let null = changedStartInfo { info, _ in put64(info, at: memoryMapAddressOffset, 0) }
            context.expect(error(reading: null) == .noMemoryMap, "no address")
        }
        run.test("refuses a memory map with no RAM") { context in
            let copy = changedStartInfo { _, table in
                put32(table, at: 16, 2)
                put32(table, at: 3 * entrySize + 16, 2)
            }
            context.expect(error(reading: copy) == .noRAM, "every entry reserved")
        }
        run.test("refuses a range past the address space") { context in
            let copy = changedStartInfo { _, table in put64(table, at: 0, UInt64(UInt.max) - 0xFFF) }
            context.expect(error(reading: copy) == .rangeOverflows, "start plus size overflows")
        }
        run.test("refuses more RAM ranges than a memory map holds") { context in
            let copy = changedStartInfo(entries: 17) { info, table in
                put32(info, at: memoryMapCountOffset, 17)
                for index in 0..<17 {
                    put64(table, at: index * entrySize, UInt64(index) * 0x10_0000)
                    put64(table, at: index * entrySize + 8, 0x10_0000)
                    put32(table, at: index * entrySize + 16, 1)
                }
            }
            context.expect(error(reading: copy) == .tooManyMemoryRanges, "17 RAM entries")
        }
    }

    // MARK: - Reading

    private static func error(at address: UInt, readable: Range<UInt>) -> StartInfoError? {
        do throws(StartInfoError) {
            _ = try StartInfo.memory(at: address, readable: readable)
            return nil
        } catch {
            return error
        }
    }

    private static func error(reading copy: Copy) -> StartInfoError? {
        error(at: copy.address, readable: copy.readable)
    }

    // MARK: - The fixture

    private static func fixtureRange() -> Range<UInt> {
        let start = fixture_pvh_start_info_address()
        return start..<(start + UInt(fixture_pvh_start_info_size()))
    }

    /// A changed copy of the fixture, and the memory the reader may read:
    /// the copy and nothing else.
    private struct Copy {
        let address: UInt
        let readable: Range<UInt>
    }

    /// Copies the fixture's start_info and memory map into the scratch
    /// buffer, with room for `entries` entries and the map's address
    /// pointing to the copy, then lets `change` edit both.
    private static func changedStartInfo(
        entries: Int = 9,
        _ change: (UnsafeMutableRawBufferPointer, UnsafeMutableRawBufferPointer) -> Void,
    ) -> Copy {
        let source = UnsafeRawBufferPointer(
            start: UnsafeRawPointer(bitPattern: fixture_pvh_start_info_address()),
            count: fixture_pvh_start_info_size(),
        )
        let size = startInfoSize + entries * entrySize
        precondition(size <= fixture_scratch_size() && source.count <= size, "the scratch buffer is too small")
        let scratch = fixture_scratch_address()
        let copy = UnsafeMutableRawBufferPointer(start: UnsafeMutableRawPointer(bitPattern: scratch), count: size)
        copy.initializeMemory(as: UInt8.self, repeating: 0)
        UnsafeMutableRawBufferPointer(rebasing: copy[0..<source.count]).copyMemory(from: source)
        put64(copy, at: memoryMapAddressOffset, UInt64(scratch) + UInt64(startInfoSize))
        change(
            UnsafeMutableRawBufferPointer(rebasing: copy[0..<startInfoSize]),
            UnsafeMutableRawBufferPointer(rebasing: copy[startInfoSize...]),
        )
        return Copy(address: scratch, readable: scratch..<(scratch + UInt(size)))
    }

    // MARK: - Little-endian bytes

    private static func put32(_ bytes: UnsafeMutableRawBufferPointer, at offset: Int, _ value: UInt32) {
        for index in 0..<4 {
            bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8))
        }
    }

    private static func put64(_ bytes: UnsafeMutableRawBufferPointer, at offset: Int, _ value: UInt64) {
        put32(bytes, at: offset, UInt32(truncatingIfNeeded: value))
        put32(bytes, at: offset + 4, UInt32(truncatingIfNeeded: value >> 32))
    }
}
