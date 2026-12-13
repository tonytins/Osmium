/// The kernel's heap: memory of any size, for Swift's classes, `Array`,
/// `String`, and the rest, through `posix_memalign` and `free`.
///
/// Requests of up to 1024 bytes come from blocks of 16, 32, 64, 128, 256,
/// 512, or 1024 bytes. Each page of blocks holds one size, with a header in
/// its first bytes saying which blocks are in use, and a block is aligned
/// to its own size. A page goes back to the page allocator as soon as its
/// last block is freed. Anything larger, or more strictly aligned, takes
/// whole pages straight from the page allocator.
///
/// Every free is checked: a pointer that isn't the start of a block or of
/// a run of pages the heap handed out is reported, never written through.
struct Heap {
    static let smallestBlock = 16
    static let largestBlock = 1024
    private static let classCount = 7

    /// The header at the start of every page of blocks.
    private struct BlockPage {
        var magic: UInt32
        var blockSize: UInt16
        var used: UInt16
        /// The next and previous pages of this size with a free block, or 0.
        var next: UInt
        var previous: UInt
        /// One bit for each block in the page, by its offset divided by the
        /// block size. 256 bits covers 16-byte blocks.
        var inUse: InlineArray<4, UInt64>
    }

    /// Marks a page of blocks, so `free` can tell one from other memory.
    private static let magic: UInt32 = 0x4845_4150 // "HEAP"

    /// For each block size, the first page with a free block, or 0.
    private var pagesWithRoom: InlineArray<7, UInt> = .init(repeating: 0)

    /// How many allocations the heap has made, so a test can check
    /// that code meant never to allocate, such as an interrupt handler's,
    /// doesn't.
    private(set) var allocations: UInt = 0

    init() {}

    /// `size` bytes, aligned to `alignment` (a power of two), from
    /// `pages`; or nil if `pages` has no room for them. A size of zero gets
    /// the smallest block, so every call returns a distinct pointer.
    mutating func allocate(size: Int, alignment: Int, from pages: inout PageAllocator) -> UnsafeMutableRawPointer? {
        precondition(size >= 0 && alignment > 0 && alignment & (alignment - 1) == 0, "invalid size or alignment")
        let needed = max(size, alignment, Self.smallestBlock)
        guard needed <= Self.largestBlock else {
            // Rounded up without overflowing, for sizes near Int.max.
            let count = size / Int(pageSize) + (size % Int(pageSize) == 0 ? 0 : 1)
            guard let address = pages.allocate(pages: max(count, 1), alignment: max(pageSize, UInt(alignment))) else {
                return nil
            }
            allocations &+= 1
            return UnsafeMutableRawPointer(bitPattern: address)
        }

        let sizeClass = Self.sizeClass(for: needed)
        var page = pagesWithRoom[sizeClass]
        if page == 0 {
            guard let fresh = pages.allocate(pages: 1) else {
                return nil
            }
            Self.header(fresh).initialize(
                to: BlockPage(
                    magic: Self.magic,
                    blockSize: UInt16(Self.blockSize(sizeClass)),
                    used: 0,
                    next: 0,
                    previous: 0,
                    inUse: .init(repeating: 0),
                )
            )
            push(fresh, sizeClass)
            page = fresh
        }

        let header = Self.header(page)
        let blockSize = Int(header.pointee.blockSize)
        for block in Self.firstBlock(blockSize)..<(Int(pageSize) / blockSize) where !Self.isInUse(header, block) {
            Self.setInUse(header, block, true)
            header.pointee.used += 1
            if Int(header.pointee.used) == Self.capacity(blockSize) {
                remove(page, sizeClass)
            }
            allocations &+= 1
            return UnsafeMutableRawPointer(bitPattern: page + UInt(block * blockSize))
        }
        preconditionFailure("a page listed with room has no free block")
    }

    /// Frees what `allocate` returned at `pointer`, giving pages back to
    /// `pages` when they empty; or says why it can't, changing nothing.
    mutating func release(_ pointer: UnsafeMutableRawPointer, to pages: inout PageAllocator) -> HeapFreeError? {
        let address = UInt(bitPattern: pointer)
        if address % pageSize == 0 {
            if case .failure(let error) = pages.release(address) {
                return .pages(error)
            }
            return nil
        }

        // Only a page of blocks is a single-page allocation with the magic
        // number; checking the page allocator first means the header read
        // is of memory the heap owns.
        let page = address & ~(pageSize - 1)
        let header = Self.header(page)
        guard pages.isSinglePage(page), header.pointee.magic == Self.magic else {
            return .notHeapMemory
        }
        let blockSize = Int(header.pointee.blockSize)
        let offset = Int(address - page)
        guard offset % blockSize == 0, offset / blockSize >= Self.firstBlock(blockSize) else {
            return .notBlockStart
        }
        let block = offset / blockSize
        guard Self.isInUse(header, block) else {
            return .notAllocated
        }

        let sizeClass = Self.sizeClass(for: blockSize)
        Self.setInUse(header, block, false)
        if Int(header.pointee.used) == Self.capacity(blockSize) {
            push(page, sizeClass)
        }
        header.pointee.used -= 1
        if header.pointee.used == 0 {
            remove(page, sizeClass)
            header.pointee.magic = 0
            pages.free(page)
        }
        return nil
    }

    // MARK: - Pages of blocks

    private static func header(_ page: UInt) -> UnsafeMutablePointer<BlockPage> {
        UnsafeMutablePointer<BlockPage>(bitPattern: page)!
    }

    private static func sizeClass(for size: Int) -> Int {
        var blockSize = smallestBlock
        var sizeClass = 0
        while blockSize < size {
            blockSize <<= 1
            sizeClass += 1
        }
        return sizeClass
    }

    private static func blockSize(_ sizeClass: Int) -> Int {
        smallestBlock << sizeClass
    }

    /// The first block after the header, which is aligned to its size.
    private static func firstBlock(_ blockSize: Int) -> Int {
        (MemoryLayout<BlockPage>.size + blockSize - 1) / blockSize
    }

    private static func capacity(_ blockSize: Int) -> Int {
        Int(pageSize) / blockSize - firstBlock(blockSize)
    }

    private static func isInUse(_ header: UnsafeMutablePointer<BlockPage>, _ block: Int) -> Bool {
        header.pointee.inUse[block / 64] & (1 << UInt64(block % 64)) != 0
    }

    private static func setInUse(_ header: UnsafeMutablePointer<BlockPage>, _ block: Int, _ inUse: Bool) {
        if inUse {
            header.pointee.inUse[block / 64] |= 1 << UInt64(block % 64)
        } else {
            header.pointee.inUse[block / 64] &= ~(1 << UInt64(block % 64))
        }
    }

    /// Adds `page` to the front of its size's list of pages with room.
    private mutating func push(_ page: UInt, _ sizeClass: Int) {
        let header = Self.header(page)
        header.pointee.previous = 0
        header.pointee.next = pagesWithRoom[sizeClass]
        if header.pointee.next != 0 {
            Self.header(header.pointee.next).pointee.previous = page
        }
        pagesWithRoom[sizeClass] = page
    }

    private mutating func remove(_ page: UInt, _ sizeClass: Int) {
        let header = Self.header(page)
        if header.pointee.previous != 0 {
            Self.header(header.pointee.previous).pointee.next = header.pointee.next
        } else {
            pagesWithRoom[sizeClass] = header.pointee.next
        }
        if header.pointee.next != 0 {
            Self.header(header.pointee.next).pointee.previous = header.pointee.previous
        }
        header.pointee.next = 0
        header.pointee.previous = 0
    }
}

/// Why the heap couldn't free a pointer.
enum HeapFreeError: Error, Equatable {
    case notHeapMemory
    case notBlockStart
    case notAllocated
    case pages(PageFreeError)

    var message: StaticString {
        switch self {
        case .notHeapMemory: "The heap didn't hand out this memory."
        case .notBlockStart: "The pointer is inside a block, not at its start."
        case .notAllocated: "The block isn't allocated: it was freed already."
        case .pages(let error): error.message
        }
    }
}

/// The kernel's heap. `posix_memalign` and `free` use it holding
/// `memoryLock`, since a thread may be preempted, and another thread use
/// the heap, at any time. Interrupt handlers never allocate.
nonisolated(unsafe) var heap = Heap()

/// Held while using `heap` or `pageAllocator`, which the heap takes its
/// pages from. No other lock is taken while it's held, so it can be taken
/// while holding any other, as ending a thread frees its closure holding
/// the thread table's.
let memoryLock = SpinLock()

/// POSIX's posix_memalign, which Embedded Swift calls for every
/// allocation. It panics when memory runs out, saying how much was asked
/// for, rather than returning ENOMEM: Swift can only trap on that, and a
/// trap doesn't say why.
@_cdecl("posix_memalign")
func posixMemalign(_ result: UnsafeMutablePointer<UnsafeMutableRawPointer?>?, _ alignment: UInt, _ size: UInt) -> CInt {
    // EINVAL, as POSIX requires for an alignment that isn't a power of two
    // multiple of a pointer's size.
    guard let result,
        alignment >= UInt(MemoryLayout<UnsafeRawPointer>.size),
        alignment & (alignment - 1) == 0,
        alignment <= UInt(Int.max), size <= UInt(Int.max)
    else {
        return 22
    }
    let allocated = memoryLock.withLock {
        heap.allocate(size: Int(size), alignment: Int(alignment), from: &pageAllocator)
    }
    guard let pointer = allocated else {
        panic("Out of memory.") {
            Console.write("  asked for ")
            Console.write(decimal: size)
            Console.write(" bytes, aligned to ")
            Console.write(decimal: alignment)
            Console.write("\n  ")
            Console.write(decimal: UInt(pageAllocator.freePages))
            Console.write(" pages free\n")
        }
    }
    result.pointee = pointer
    return 0
}

/// C's free. A null pointer does nothing; anything the heap didn't hand
/// out panics.
@_cdecl("free")
func heapFree(_ pointer: UnsafeMutableRawPointer?) {
    guard let pointer else {
        return
    }
    let failure = memoryLock.withLock {
        heap.release(pointer, to: &pageAllocator)
    }
    if let error = failure {
        panic("Can't free this heap memory.") {
            Console.write("  ")
            Console.write(error.message)
            Console.write("\n  address ")
            Console.write(hex: UInt(bitPattern: pointer))
            Console.write("\n")
        }
    }
}
