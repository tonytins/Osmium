/// Mapping the RAM beyond what each `Boot.S` maps at boot.
///
/// The boot map covers `Platform.mappedMemory`. `mapMemory` adds the rest
/// of the RAM the boot loader reported, one to one, in 2 MiB pages or
/// larger, up to `Platform.memoryLimit`. Holes between RAM ranges, such as
/// x86_64's PCI hole below 4 GiB, stay unmapped.
///
/// The page tables come from a fixed pool in `.bss`, since the page
/// allocator keeps its records in the RAM being mapped. Nothing here
/// allocates.

/// The smallest page `mapMemory` maps RAM with: a level 2 block on aarch64
/// and a page directory entry on x86_64.
let largePageSize: UInt = 0x20_0000

/// The 4 KiB page tables each `Boot.S` sets aside in `.bss`, for the
/// tables that mapping RAM and devices needs. They start zeroed, which is
/// an empty table on both architectures.
struct PageTablePool {
    private var next: UInt
    private let end: UInt

    init(start: UInt, end: UInt) {
        next = start
        self.end = end
    }

    /// How many tables are left.
    var remaining: Int { Int((end - next) / pageSize) }

    /// The address of an unused, zeroed table, or nil if none is left.
    mutating func take() -> UInt? {
        guard next < end else {
            return nil
        }
        defer { next += pageSize }
        return next
    }
}

nonisolated(unsafe) var pageTablePool = PageTablePool(start: page_table_pool_start_address(), end: page_table_pool_end_address())

/// How `mapMemory` handles one RAM range: the part the boot map already
/// covers, and the part it needs to map.
struct RangeMapping: Equatable {
    /// The part inside `bootMap`, which is reachable as it is.
    var alreadyMapped: MemoryRange?
    /// The part above `bootMap` and below the limit, shrunk inward to whole
    /// 2 MiB pages.
    var toMap: MemoryRange?
}

/// Splits `range` for mapping. `bootMap` must end on a 2 MiB boundary, so
/// the two parts meet when both exist. RAM below `bootMap` isn't
/// reachable: on aarch64, that's where the devices are.
func split(_ range: MemoryRange, bootMap: Range<UInt>, limit: UInt) -> RangeMapping {
    var mapping = RangeMapping()
    let bootStart = max(range.start, bootMap.lowerBound)
    let bootEnd = min(range.end, bootMap.upperBound)
    if bootStart < bootEnd {
        mapping.alreadyMapped = MemoryRange(start: bootStart, size: bootEnd - bootStart)
    }

    let start = max(range.start, bootMap.upperBound)
    let end = min(range.end, limit)
    guard start < end, start <= UInt.max - (largePageSize - 1) else {
        return mapping
    }
    let first = (start + largePageSize - 1) & ~(largePageSize - 1)
    let last = end & ~(largePageSize - 1)
    if first < last {
        mapping.toMap = MemoryRange(start: first, size: last - first)
    }
    return mapping
}

/// Maps every RAM range in `ram` beyond the boot map, and returns the RAM
/// the kernel can now reach. RAM above `Platform.memoryLimit`, and any the
/// page table pool runs out before, is left out.
func mapMemory(_ ram: MemoryMap) -> MemoryMap {
    var reachable = MemoryMap()
    for index in 0..<ram.count {
        let mapping = split(ram[index], bootMap: Platform.mappedMemory, limit: Platform.memoryLimit)
        var piece = mapping.alreadyMapped
        if let toMap = mapping.toMap {
            let end = Platform.mapRAM(toMap)
            if end > toMap.start {
                let mapped = MemoryRange(start: toMap.start, size: end - toMap.start)
                if let before = piece {
                    precondition(before.end == mapped.start, "Platform.mappedMemory must end on a 2 MiB boundary")
                    piece = MemoryRange(start: before.start, size: before.size + mapped.size)
                } else {
                    piece = mapped
                }
            }
        }
        // Each RAM range gives at most one piece, so this never overflows.
        if let piece {
            _ = reachable.append(piece)
        }
    }
    return reachable
}
