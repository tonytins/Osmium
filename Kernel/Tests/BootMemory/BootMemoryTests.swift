/// Working out the usable pages from the RAM, the reservations, and what
/// the kernel can reach, and the memory this boot reported.
enum Suite {
    static let name: StaticString = "BootMemory"

    private static let mebibyte: UInt = 0x10_0000
    private static let everything: Range<UInt> = 0..<UInt.max
    private static let noKernel = MemoryRange(start: 0, size: 0)

    static func run(_ run: inout TestRun) {
        run.test("this boot's usable memory avoids everything in use") { context in
            let usable = findUsableMemory(context.memory)
            context.expect(usable.count > 0, "some memory is usable")
            context.expect(usable.totalSize >= 100 * mebibyte, "most of the 128 MiB is usable")
            let kernel = MemoryRange(start: kernel_image_start(), size: kernel_image_end() - kernel_image_start())
            for index in 0..<usable.count {
                let range = usable[index]
                context.expect(range.start % pageSize == 0 && range.size % pageSize == 0, "whole pages")
                context.expect(!overlaps(range, kernel), "not the kernel")
                context.expect(
                    Platform.mappedMemory.lowerBound <= range.start && range.end <= Platform.mappedMemory.upperBound,
                    "within the mapped memory",
                )
                for reserved in 0..<context.memory.reserved.count {
                    context.expect(!overlaps(range, context.memory.reserved[reserved].range), "not reserved")
                }
            }
            #if arch(x86_64)
            context.expect(usable[0].start >= mebibyte, "nothing below 1 MiB")
            #endif
        }

        run.test("RAM with nothing reserved is all usable") { context in
            let usable = usableMemory(boot(ram: (0x4000_0000, 128 * mebibyte)), kernel: noKernel, reachable: everything)
            context.expect(usable?.count == 1, "one range")
            context.expect(usable?[0] == MemoryRange(start: 0x4000_0000, size: 128 * mebibyte), "all of it")
        }
        run.test("RAM shrinks to whole pages") { context in
            let usable = usableMemory(boot(ram: (0x1001, 0x3000)), kernel: noKernel, reachable: everything)
            context.expect(usable?[0] == MemoryRange(start: 0x2000, size: 0x2000), "0x2000 to 0x4000")
            let tiny = usableMemory(boot(ram: (0x1001, 0x1000)), kernel: noKernel, reachable: everything)
            context.expect(tiny?.count == 0, "less than a whole page is nothing")
        }
        run.test("a reservation splits RAM, grown to whole pages") { context in
            var memory = boot(ram: (0, 0x10_0000))
            _ = memory.reserved.append(MemoryRange(start: 0x1580, size: 0x38), "start_info")
            let usable = usableMemory(memory, kernel: noKernel, reachable: everything)
            context.expect(usable?.count == 2, "two ranges")
            context.expect(usable?[0] == MemoryRange(start: 0, size: 0x1000), "before the reserved page")
            context.expect(usable?[1] == MemoryRange(start: 0x2000, size: 0xF_E000), "after it")
        }
        run.test("reservations at the edges trim RAM") { context in
            var memory = boot(ram: (0x10_0000, 0x10_0000))
            _ = memory.reserved.append(MemoryRange(start: 0, size: 0x10_1000), "below and into the start")
            _ = memory.reserved.append(MemoryRange(start: 0x1F_F000, size: 0x10_0000), "the end and beyond")
            let usable = usableMemory(memory, kernel: noKernel, reachable: everything)
            context.expect(usable?.count == 1, "one range")
            context.expect(usable?[0] == MemoryRange(start: 0x10_1000, size: 0xF_E000), "the middle")
        }
        run.test("the kernel image isn't usable") { context in
            let kernel = MemoryRange(start: 0x10_0000, size: 0x1_A250)
            let usable = usableMemory(boot(ram: (0x10_0000, 0x7ED_F000)), kernel: kernel, reachable: everything)
            context.expect(usable?[0].start == 0x11_B000, "starts after the kernel's last page")
        }
        run.test("RAM is limited to what the kernel can reach") { context in
            // q35 with 4 GiB: below the PCI hole, and above 4 GiB.
            var memory = boot(ram: (0x10_0000, 0x7FED_F000))
            _ = memory.ram.append(MemoryRange(start: 0x1_0000_0000, size: 0x8000_0000))
            let usable = usableMemory(memory, kernel: noKernel, reachable: 0..<0x4000_0000)
            context.expect(usable?.count == 1, "only the first range")
            context.expect(usable?[0] == MemoryRange(start: 0x10_0000, size: 0x3FF0_0000), "up to 1 GiB")
        }
        run.test("a reservation can end at the top of the address space") { context in
            var memory = boot(ram: (UInt.max - 0xF_FFFF, 0x10_0000 - 1))
            // The last page, from 0x...f000 up to UInt.max itself.
            _ = memory.reserved.append(MemoryRange(start: UInt.max - 0xFFF, size: 0xFFF), "the last page")
            let usable = usableMemory(memory, kernel: noKernel, reachable: everything)
            context.expect(usable?.count == 1, "one range")
            context.expect(usable?[0].end == UInt.max - 0xFFF, "up to the last page")
        }
        run.test("too many pieces is reported, not cut short") { context in
            var memory = boot(ram: (0, 16 * mebibyte))
            for index in 0..<16 {
                _ = memory.reserved.append(MemoryRange(start: UInt(index) * mebibyte + 0x1000, size: 0x1000), "a hole")
            }
            let usable = usableMemory(memory, kernel: noKernel, reachable: everything)
            context.expect(usable == nil, "17 ranges don't fit")
        }
        run.test("a reservation list holds 16, ignoring empty ones") { context in
            var list = ReservationList()
            context.expect(list.append(MemoryRange(start: 0x1000, size: 0), "nothing"), "an empty range is accepted")
            context.expect(list.count == 0, "and not kept")
            var accepted = 0
            for index in 0..<17 where list.append(MemoryRange(start: UInt(index) * 0x1000, size: 0x1000), "a page") {
                accepted += 1
            }
            context.expect(accepted == ReservationList.capacity, "16, then full")
        }
    }

    private static func boot(ram: (start: UInt, size: UInt)) -> BootMemory {
        var map = MemoryMap()
        _ = map.append(MemoryRange(start: ram.start, size: ram.size))
        return BootMemory(ram: map, reserved: ReservationList())
    }

    private static func overlaps(_ a: MemoryRange, _ b: MemoryRange) -> Bool {
        a.start < b.end && b.start < a.end
    }
}
