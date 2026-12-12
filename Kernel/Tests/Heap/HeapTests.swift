/// The heap: blocks, whole pages, alignment, giving pages back, and
/// refusing frees it can't vouch for. Most tests use their own heap over a
/// page allocator of pages borrowed from the boot's, so nothing they do
/// reaches the kernel's heap.
enum Suite {
    static let name: StaticString = "Heap"

    static func run(_ run: inout TestRun) {
        run.test("blocks are aligned to their size") { context in
            withSmallHeap(context: &context) { heap, pages, context in
                for size in [1, 16, 17, 100, 1000, 1024] {
                    guard let pointer = heap.allocate(size: size, alignment: 1, from: &pages) else {
                        context.expect(false, "a block")
                        return
                    }
                    var block = 16
                    while block < size { block <<= 1 }
                    context.expect(UInt(bitPattern: pointer) % UInt(block) == 0, "aligned to the block size")
                    context.expect(UInt(bitPattern: pointer) % pageSize != 0, "not at a page start, where the header is")
                }
            }
        }
        run.test("blocks don't overlap") { context in
            withSmallHeap(context: &context) { heap, pages, context in
                // Fill 100 blocks of 48 bytes with their own number, then
                // check none was overwritten.
                var pointers: InlineArray<100, UInt> = .init(repeating: 0)
                for index in 0..<100 {
                    let pointer = heap.allocate(size: 48, alignment: 8, from: &pages)!
                    pointer.initializeMemory(as: UInt8.self, repeating: UInt8(index), count: 48)
                    pointers[index] = UInt(bitPattern: pointer)
                }
                var intact = true
                for index in 0..<100 {
                    let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: pointers[index]), count: 48)
                    for byte in bytes where byte != UInt8(index) { intact = false }
                }
                context.expect(intact, "every block kept its own bytes")
            }
        }
        run.test("a size of zero still gets its own block") { context in
            withSmallHeap(context: &context) { heap, pages, context in
                let a = heap.allocate(size: 0, alignment: 8, from: &pages)
                let b = heap.allocate(size: 0, alignment: 8, from: &pages)
                context.expect(a != nil && b != nil && a != b, "two distinct pointers")
            }
        }
        run.test("large or strictly aligned requests take whole pages") { context in
            withSmallHeap(context: &context) { heap, pages, context in
                let before = pages.freePages
                let large = heap.allocate(size: 5000, alignment: 16, from: &pages)
                context.expect(large != nil && UInt(bitPattern: large!) % pageSize == 0, "page aligned")
                context.expect(pages.freePages == before - 2, "two pages for 5000 bytes")
                let aligned = heap.allocate(size: 64, alignment: 16384, from: &pages)
                context.expect(aligned != nil && UInt(bitPattern: aligned!) % 16384 == 0, "aligned to 16 KiB")
                context.expect(heap.release(large!, to: &pages) == nil, "freed")
                context.expect(heap.release(aligned!, to: &pages) == nil, "freed")
                context.expect(pages.freePages == before, "all pages back")
            }
        }
        run.test("a page goes back when its last block is freed") { context in
            withSmallHeap(context: &context) { heap, pages, context in
                let before = pages.freePages
                let a = heap.allocate(size: 32, alignment: 8, from: &pages)!
                let b = heap.allocate(size: 32, alignment: 8, from: &pages)!
                context.expect(pages.freePages == before - 1, "one page for both")
                context.expect(heap.release(a, to: &pages) == nil, "first freed")
                context.expect(pages.freePages == before - 1, "the page stays while b uses it")
                context.expect(heap.release(b, to: &pages) == nil, "second freed")
                context.expect(pages.freePages == before, "then it goes back")
            }
        }
        run.test("a full page makes room on a new one, and is reused after a free") { context in
            withSmallHeap(context: &context) { heap, pages, context in
                // 1024-byte blocks: the header takes the first, so three fit.
                let before = pages.freePages
                let a = heap.allocate(size: 1024, alignment: 8, from: &pages)!
                _ = heap.allocate(size: 1024, alignment: 8, from: &pages)!
                _ = heap.allocate(size: 1024, alignment: 8, from: &pages)!
                context.expect(pages.freePages == before - 1, "three blocks on one page")
                let d = heap.allocate(size: 1024, alignment: 8, from: &pages)!
                context.expect(pages.freePages == before - 2, "the fourth on a second page")
                context.expect(heap.release(a, to: &pages) == nil, "a freed")
                let e = heap.allocate(size: 1024, alignment: 8, from: &pages)!
                context.expect(pages.freePages == before - 2, "no third page")
                context.expect(e == a && e != d, "a's block, on the first page, is used again")
            }
        }
        run.test("runs out without crashing") { context in
            withSmallHeap(context: &context) { heap, pages, context in
                context.expect(heap.allocate(size: 64 * Int(pageSize), alignment: 8, from: &pages) == nil, "more than it has")
                context.expect(heap.allocate(size: Int.max, alignment: 8, from: &pages) == nil, "Int.max bytes")
                var count = 0
                while heap.allocate(size: 1024, alignment: 8, from: &pages) != nil { count += 1 }
                context.expect(count == 63 * 3, "every 1024-byte block of 63 pages")
            }
        }
        run.test("refuses to free what it didn't hand out") { context in
            withSmallHeap(context: &context) { heap, pages, context in
                let block = heap.allocate(size: 64, alignment: 8, from: &pages)!
                context.expect(heap.release(block + 8, to: &pages) == .notBlockStart, "inside a block")
                let page = UInt(bitPattern: block) & ~(pageSize - 1)
                context.expect(heap.release(UnsafeMutableRawPointer(bitPattern: page + 16)!, to: &pages) == .notBlockStart, "in the header")
                context.expect(heap.release(block + 64, to: &pages) == .notAllocated, "a free block")
                let run = pages.allocate(pages: 2)!
                context.expect(heap.release(UnsafeMutableRawPointer(bitPattern: run + 64)!, to: &pages) == .notHeapMemory, "pages not from the heap")
                context.expect(
                    heap.release(UnsafeMutableRawPointer(bitPattern: run + pageSize)!, to: &pages) == .pages(.notAllocationStart),
                    "inside a run of pages",
                )
                context.expect(heap.release(block, to: &pages) == nil, "the block itself")
                context.expect(heap.release(block, to: &pages) != nil, "but not twice")
            }
        }
        run.test("posix_memalign follows POSIX") { context in
            var pointer: UnsafeMutableRawPointer?
            context.expect(posixMemalign(&pointer, 3, 8) == 22, "EINVAL for an alignment that isn't a power of two")
            context.expect(posixMemalign(&pointer, 4, 8) == 22, "EINVAL for one smaller than a pointer")
            context.expect(posixMemalign(nil, 8, 8) == 22, "EINVAL with nowhere to put the pointer")
            context.expect(posixMemalign(&pointer, 64, 8) == 0 && UInt(bitPattern: pointer) % 64 == 0, "aligned")
            heapFree(pointer)
            heapFree(nil)
        }
    }

    /// Borrows 64 pages from the boot's allocator, and runs `body` with an
    /// empty heap and a page allocator over them, which hands out 63.
    private static func withSmallHeap(
        context: inout TestContext,
        _ body: (inout Heap, inout PageAllocator, inout TestContext) -> Void,
    ) {
        guard let borrowed = pageAllocator.allocate(pages: 64) else {
            context.expect(false, "64 pages to borrow")
            return
        }
        var usable = MemoryMap()
        _ = usable.append(MemoryRange(start: borrowed, size: 64 * pageSize))
        var pages = PageAllocator(usable: usable)
        var heap = Heap()
        body(&heap, &pages, &context)
        pageAllocator.free(borrowed)
    }
}
