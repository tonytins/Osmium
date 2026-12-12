/// Hands out runs of whole pages from the usable memory, and takes them
/// back.
///
/// Each usable range is a zone. A zone's first pages hold one byte of
/// state for each of its other pages, so the allocator needs no memory but
/// what it manages. An allocation is a run of pages in one zone: its first
/// page is marked as a start and the rest as continuations, so `free`
/// needs only the address, and can tell a double free, or an address that
/// isn't the start of an allocation, from a real one.
///
/// Allocation is first fit, scanning each zone's states in order. Pages
/// aren't cleared when they're handed out.
struct PageAllocator {
    static let zoneCapacity = 16

    private struct Zone {
        /// The address of the first page the zone hands out.
        var start: UInt
        var pageCount: Int
        /// One byte for each page, in the zone's own first pages.
        var states: UnsafeMutablePointer<UInt8>?

        var end: UInt { start + UInt(pageCount) * pageSize }
    }

    // Page states.
    private static let free: UInt8 = 0
    private static let allocationStart: UInt8 = 1
    private static let continuation: UInt8 = 2

    private var zones: InlineArray<16, Zone> = .init(repeating: Zone(start: 0, pageCount: 0, states: nil))
    private(set) var zoneCount = 0
    /// The pages the allocator hands out, free or not.
    private(set) var totalPages = 0
    private(set) var freePages = 0
    /// The pages holding the zones' states.
    private(set) var recordPages = 0

    /// An allocator with no memory, which can't allocate anything.
    init() {}

    /// Manages `usable`, which must be whole pages nothing else uses, as
    /// `findUsableMemory` gives. A range too small to hold its own states
    /// and a page to hand out is left unused.
    init(usable: MemoryMap) {
        for index in 0..<usable.count {
            let range = usable[index]
            precondition(range.start % pageSize == 0 && range.size % pageSize == 0, "usable memory must be whole pages")
            let pages = Int(range.size / pageSize)
            // One page of states covers 4096 pages, so this is a little
            // more than needed, never less.
            let records = (pages + Int(pageSize) - 1) / Int(pageSize)
            guard pages > records else {
                continue
            }
            let states = UnsafeMutablePointer<UInt8>(bitPattern: range.start)!
            let zone = Zone(start: range.start + UInt(records) * pageSize, pageCount: pages - records, states: states)
            states.initialize(repeating: Self.free, count: zone.pageCount)
            zones[zoneCount] = zone
            zoneCount += 1
            totalPages += zone.pageCount
            freePages += zone.pageCount
            recordPages += records
        }
    }

    /// The address of `count` free pages in a row, starting at a multiple
    /// of `alignment`, now allocated; or nil if no zone has such a run.
    /// `alignment` is a power of two, at least `pageSize`.
    mutating func allocate(pages count: Int, alignment: UInt = pageSize) -> UInt? {
        precondition(count > 0, "allocate at least one page")
        precondition(alignment >= pageSize && alignment & (alignment - 1) == 0, "alignment must be a power of two of at least a page")
        guard count <= freePages else {
            return nil
        }
        for zoneIndex in 0..<zoneCount {
            let zone = zones[zoneIndex]
            guard let states = zone.states, count <= zone.pageCount else {
                continue
            }
            var first = 0
            while first <= zone.pageCount - count {
                let address = zone.start + UInt(first) * pageSize
                if address % alignment != 0 {
                    first += 1
                    continue
                }
                // The first page in the candidate run that's taken, if any.
                var taken: Int?
                for page in first..<(first + count) where states[page] != Self.free {
                    taken = page
                    break
                }
                if let taken {
                    first = taken + 1
                    continue
                }
                states[first] = Self.allocationStart
                for page in (first + 1)..<(first + count) {
                    states[page] = Self.continuation
                }
                freePages -= count
                return address
            }
        }
        return nil
    }

    /// Frees the allocation that starts at `address`, and returns how many
    /// pages it held; or says why it can't, changing nothing.
    mutating func release(_ address: UInt) -> Result<Int, PageFreeError> {
        guard let zoneIndex = zone(containing: address), let states = zones[zoneIndex].states else {
            return .failure(.notManaged)
        }
        let zone = zones[zoneIndex]
        guard address % pageSize == 0 else {
            return .failure(.notPageStart)
        }
        let first = Int((address - zone.start) / pageSize)
        switch states[first] {
        case Self.allocationStart:
            break
        case Self.free:
            return .failure(.notAllocated)
        case Self.continuation:
            return .failure(.notAllocationStart)
        default:
            return .failure(.corrupt)
        }
        states[first] = Self.free
        var count = 1
        while first + count < zone.pageCount, states[first + count] == Self.continuation {
            states[first + count] = Self.free
            count += 1
        }
        freePages += count
        return .success(count)
    }

    /// Frees the allocation that starts at `address`, and panics, saying
    /// why, if `address` isn't one.
    mutating func free(_ address: UInt) {
        if case .failure(let error) = release(address) {
            panic("Can't free these pages.") {
                Console.write("  ")
                Console.write(error.message)
                Console.write("\n  address ")
                Console.write(hex: address)
                Console.write("\n")
            }
        }
    }

    /// Whether `address` is the start of an allocation of exactly one page.
    func isSinglePage(_ address: UInt) -> Bool {
        guard address % pageSize == 0, let index = zone(containing: address), let states = zones[index].states else {
            return false
        }
        let page = Int((address - zones[index].start) / pageSize)
        let next = page + 1 < zones[index].pageCount ? states[page + 1] : Self.free
        return states[page] == Self.allocationStart && next != Self.continuation
    }

    private func zone(containing address: UInt) -> Int? {
        for index in 0..<zoneCount where zones[index].start <= address && address < zones[index].end {
            return index
        }
        return nil
    }
}

/// Why the page allocator couldn't free an address.
enum PageFreeError: Error, Equatable {
    case notManaged
    case notPageStart
    case notAllocated
    case notAllocationStart
    case corrupt

    var message: StaticString {
        switch self {
        case .notManaged: "The page allocator doesn't manage this address."
        case .notPageStart: "The address isn't the start of a page."
        case .notAllocated: "The page isn't allocated: it was never handed out, or it was freed already."
        case .notAllocationStart: "The page is inside an allocation, not its start."
        case .corrupt: "The page's state is corrupt."
        }
    }
}

/// The kernel's page allocator, set up by `kmain` from the usable memory.
/// Osmium runs on one core with interrupts masked, so nothing else can
/// touch it at the same time.
nonisolated(unsafe) var pageAllocator = PageAllocator()
