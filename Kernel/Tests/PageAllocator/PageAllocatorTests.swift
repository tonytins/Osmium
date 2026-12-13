/// The page allocator: the one this boot set up, and small ones over
/// pages borrowed from it, where every page's fate can be checked.
enum Suite {
    static let name: StaticString = "PageAllocator"

    static func run(_ run: inout TestRun) {
        run.test("the boot's allocator manages the usable memory") { context in
            let usable = findUsableMemory(context.memory, reachable: context.reachable)
            var pages = 0
            var records = 0
            for index in 0..<usable.count {
                let count = Int(usable[index].size / pageSize)
                let needed = (count + 4095) / 4096
                if count > needed {
                    pages += count - needed
                    records += needed
                }
            }
            context.expect(pageAllocator.totalPages == pages, "every usable page but the records")
            context.expect(pageAllocator.recordPages == records, "one page of records per 4096 pages")
            // The boot's heap allocations, such as the console's input
            // queue, fit in one page of each heap size class.
            let used = pages - pageAllocator.freePages
            context.expect(used >= 0 && used <= 7, "only the heap's first pages allocated")
        }
        run.test("the boot's allocator hands out usable pages") { context in
            let usable = findUsableMemory(context.memory, reachable: context.reachable)
            let freeBefore = pageAllocator.freePages
            guard let address = pageAllocator.allocate(pages: 2) else {
                context.expect(false, "two pages")
                return
            }
            var inside = false
            for index in 0..<usable.count where usable[index].start <= address && address + 2 * pageSize <= usable[index].end {
                inside = true
            }
            context.expect(inside, "inside one usable range")
            context.expect(address % pageSize == 0, "page aligned")
            // The pages are memory the test can use.
            let bytes = UnsafeMutableRawBufferPointer(start: UnsafeMutableRawPointer(bitPattern: address), count: Int(2 * pageSize))
            bytes.initializeMemory(as: UInt8.self, repeating: 0xA5)
            context.expect(bytes[0] == 0xA5 && bytes[bytes.count - 1] == 0xA5, "writable")
            context.expect(pageAllocator.release(address) == .success(2), "two pages back")
            context.expect(pageAllocator.freePages == freeBefore, "all free again")
        }

        // The rest use their own allocator over 64 borrowed pages: one for
        // its records, then 63 to hand out, starting at `first`.
        run.test("hands out pages first fit, until none are left") { context in
            withSmallAllocator(context: &context) { allocator, first, context in
                context.expect(allocator.totalPages == 63, "63 pages")
                context.expect(allocator.allocate(pages: 1) == first, "the first page")
                context.expect(allocator.allocate(pages: 1) == first + pageSize, "the next one")
                context.expect(allocator.allocate(pages: 61) == first + 2 * pageSize, "the rest in one run")
                context.expect(allocator.freePages == 0, "nothing free")
                context.expect(allocator.allocate(pages: 1) == nil, "then nothing")
            }
        }
        run.test("refuses a run longer than any free one") { context in
            withSmallAllocator(context: &context) { allocator, first, context in
                context.expect(allocator.allocate(pages: 64) == nil, "more than the zone")
                _ = allocator.allocate(pages: 30)
                let middle = allocator.allocate(pages: 3)
                _ = allocator.allocate(pages: 30)
                context.expect(middle == first + 30 * pageSize, "between the others")
                _ = allocator.release(middle!)
                context.expect(allocator.allocate(pages: 4) == nil, "a 3-page hole doesn't hold 4")
                context.expect(allocator.allocate(pages: 3) == middle, "but holds 3")
            }
        }
        run.test("skips runs that are too short") { context in
            withSmallAllocator(context: &context) { allocator, first, context in
                let a = allocator.allocate(pages: 1)!
                _ = allocator.allocate(pages: 1)
                _ = allocator.release(a)
                context.expect(allocator.allocate(pages: 2) == first + 2 * pageSize, "past the one-page hole")
                context.expect(allocator.allocate(pages: 1) == a, "which a single page then fills")
            }
        }
        run.test("aligns a run") { context in
            withSmallAllocator(context: &context) { allocator, _, context in
                let alignment = 8 * pageSize
                let address = allocator.allocate(pages: 2, alignment: alignment)
                context.expect(address != nil && address! % alignment == 0, "on a 32 KiB boundary")
                let again = allocator.allocate(pages: 1, alignment: alignment)
                context.expect(again != nil && again! == address! + alignment, "the next boundary")
            }
        }
        run.test("frees whole runs and counts them") { context in
            withSmallAllocator(context: &context) { allocator, _, context in
                let run = allocator.allocate(pages: 5)!
                context.expect(allocator.freePages == 58, "5 taken")
                context.expect(allocator.release(run) == .success(5), "5 freed")
                context.expect(allocator.freePages == 63, "all free")
                context.expect(allocator.allocate(pages: 63) != nil, "and in one run again")
            }
        }
        run.test("refuses to free what it didn't hand out") { context in
            withSmallAllocator(context: &context) { allocator, first, context in
                let run = allocator.allocate(pages: 3)!
                context.expect(allocator.release(run + 8) == .failure(.notPageStart), "inside a page")
                context.expect(allocator.release(run + pageSize) == .failure(.notAllocationStart), "a later page of the run")
                context.expect(allocator.release(run + 3 * pageSize) == .failure(.notAllocated), "a free page")
                context.expect(allocator.release(first - pageSize) == .failure(.notManaged), "the page of records")
                context.expect(allocator.release(first + 63 * pageSize) == .failure(.notManaged), "past the end")
                context.expect(allocator.release(0) == .failure(.notManaged), "null")
                context.expect(allocator.freePages == 60, "nothing changed")
                context.expect(allocator.release(run) == .success(3), "the real start")
                context.expect(allocator.release(run) == .failure(.notAllocated), "twice")
            }
        }
        run.test("uses later zones when earlier ones are full") { context in
            guard let borrowed = pageAllocator.allocate(pages: 8) else {
                context.expect(false, "eight pages to borrow")
                return
            }
            // Two zones of four pages: one of records, three to hand out.
            var usable = MemoryMap()
            _ = usable.append(MemoryRange(start: borrowed, size: 4 * pageSize))
            _ = usable.append(MemoryRange(start: borrowed + 4 * pageSize, size: 4 * pageSize))
            var allocator = PageAllocator(usable: usable)
            context.expect(allocator.zoneCount == 2 && allocator.totalPages == 6, "two zones of three")
            context.expect(allocator.allocate(pages: 2) == borrowed + pageSize, "the first zone")
            context.expect(allocator.allocate(pages: 2) == borrowed + 5 * pageSize, "doesn't fit there, so the second")
            context.expect(allocator.allocate(pages: 4) == nil, "no zone holds four")
            pageAllocator.free(borrowed)
        }
        run.test("leaves out a range too small for its records") { context in
            // A borrowed page, so a mistake writes over nothing that matters.
            guard let borrowed = pageAllocator.allocate(pages: 1) else {
                context.expect(false, "a page to borrow")
                return
            }
            var usable = MemoryMap()
            _ = usable.append(MemoryRange(start: borrowed, size: pageSize))
            var allocator = PageAllocator(usable: usable)
            context.expect(allocator.zoneCount == 0 && allocator.totalPages == 0, "no zone")
            context.expect(allocator.allocate(pages: 1) == nil, "nothing to hand out")
            pageAllocator.free(borrowed)
        }
    }

    /// Borrows 64 pages from the boot's allocator, runs `body` with an
    /// allocator over them and the first page it hands out, and gives them
    /// back.
    private static func withSmallAllocator(
        context: inout TestContext,
        _ body: (inout PageAllocator, UInt, inout TestContext) -> Void,
    ) {
        guard let borrowed = pageAllocator.allocate(pages: 64) else {
            context.expect(false, "64 pages to borrow")
            return
        }
        var usable = MemoryMap()
        _ = usable.append(MemoryRange(start: borrowed, size: 64 * pageSize))
        var allocator = PageAllocator(usable: usable)
        body(&allocator, borrowed + pageSize, &context)
        pageAllocator.free(borrowed)
    }
}
