/// A range of physical memory.
struct MemoryRange: Equatable {
    var start: UInt
    var size: UInt

    /// The first address after the range. `MemoryMap` only holds ranges
    /// that end within the address space.
    var end: UInt { start + size }
}

/// Up to `capacity` ranges of physical memory, in the order they were
/// added, such as the RAM the boot loader reported. The capacity is fixed
/// because the kernel builds these before it has a heap.
struct MemoryMap {
    static let capacity = 16

    private var ranges: InlineArray<16, MemoryRange> = .init(repeating: MemoryRange(start: 0, size: 0))
    private(set) var count = 0

    subscript(index: Int) -> MemoryRange {
        precondition(index >= 0 && index < count, "memory map index out of range")
        return ranges[index]
    }

    /// Adds `range`, unless the map is full. Ranges must be non-empty and
    /// end within the address space.
    mutating func append(_ range: MemoryRange) -> Bool {
        precondition(range.size > 0 && range.start <= UInt.max - range.size, "invalid memory range")
        guard count < Self.capacity else {
            return false
        }
        ranges[count] = range
        count += 1
        return true
    }

    /// The size of all the ranges together.
    var totalSize: UInt {
        var total: UInt = 0
        for index in 0..<count {
            total &+= ranges[index].size
        }
        return total
    }
}

/// The size of a page: the unit the kernel hands memory out in.
let pageSize: UInt = 4096

/// A range of memory that something is using, and what.
struct Reservation {
    var range: MemoryRange
    var reason: StaticString
}

/// Up to `capacity` reservations, in the order they were added.
struct ReservationList {
    static let capacity = 16

    private var reservations: InlineArray<16, Reservation> = .init(
        repeating: Reservation(range: MemoryRange(start: 0, size: 0), reason: "")
    )
    private(set) var count = 0

    subscript(index: Int) -> Reservation {
        precondition(index >= 0 && index < count, "reservation index out of range")
        return reservations[index]
    }

    /// Adds `range`, unless the list is full. A range of size zero is
    /// accepted and ignored, since it reserves nothing. Ranges must end
    /// within the address space.
    mutating func append(_ range: MemoryRange, _ reason: StaticString) -> Bool {
        precondition(range.start <= UInt.max - range.size, "invalid reserved range")
        guard range.size > 0 else {
            return true
        }
        guard count < Self.capacity else {
            return false
        }
        reservations[count] = Reservation(range: range, reason: reason)
        count += 1
        return true
    }
}

/// What the boot loader said about memory: the RAM, and the parts of it
/// that firmware, the boot loader, or its own data are using.
struct BootMemory {
    var ram: MemoryMap
    var reserved: ReservationList
}

/// The whole pages of RAM nothing is using: `ram`, limited to `reachable`,
/// without `reserved` or the kernel image. Ranges shrink inward to page
/// boundaries; reservations grow outward to them. Returns nil if the
/// result needs more than `MemoryMap.capacity` ranges.
func usableMemory(_ memory: BootMemory, kernel: MemoryRange, reachable: Range<UInt>) -> MemoryMap? {
    var usable = MemoryMap()
    for index in 0..<memory.ram.count {
        let range = memory.ram[index]
        let start = max(range.start, reachable.lowerBound)
        let end = min(range.end, reachable.upperBound)
        guard let pages = wholePages(start, end) else {
            continue
        }
        guard usable.append(pages) else {
            return nil
        }
    }

    guard var result = subtract(kernel, from: usable) else {
        return nil
    }
    for index in 0..<memory.reserved.count {
        guard let next = subtract(memory.reserved[index].range, from: result) else {
            return nil
        }
        result = next
    }
    return result
}

/// The pages that lie wholly in `start..<end`, or nil if there are none.
private func wholePages(_ start: UInt, _ end: UInt) -> MemoryRange? {
    guard start < end, start <= UInt.max - (pageSize - 1) else {
        return nil
    }
    let first = (start + pageSize - 1) & ~(pageSize - 1)
    let last = end & ~(pageSize - 1)
    guard first < last else {
        return nil
    }
    return MemoryRange(start: first, size: last - first)
}

/// `map` without `taken`, grown outward to whole pages.
private func subtract(_ taken: MemoryRange, from map: MemoryMap) -> MemoryMap? {
    guard taken.size > 0 else {
        return map
    }
    let takenStart = taken.start & ~(pageSize - 1)
    // A reservation ending in the last page takes it all, up to UInt.max.
    let takenEnd = taken.end > UInt.max - (pageSize - 1)
        ? UInt.max
        : (taken.end + pageSize - 1) & ~(pageSize - 1)

    var result = MemoryMap()
    for index in 0..<map.count {
        let range = map[index]
        guard takenStart < range.end, range.start < takenEnd else {
            guard result.append(range) else { return nil }
            continue
        }
        if range.start < takenStart {
            guard result.append(MemoryRange(start: range.start, size: takenStart - range.start)) else { return nil }
        }
        if takenEnd < range.end {
            guard result.append(MemoryRange(start: takenEnd, size: range.end - takenEnd)) else { return nil }
        }
    }
    return result
}

/// The usable memory for this boot: `memory` without the kernel image,
/// within what `Platform.mappedMemory` reaches. Panics if it splits into
/// more ranges than a `MemoryMap` holds.
func findUsableMemory(_ memory: BootMemory) -> MemoryMap {
    let start = kernel_image_start()
    let kernel = MemoryRange(start: start, size: kernel_image_end() - start)
    guard let usable = usableMemory(memory, kernel: kernel, reachable: Platform.mappedMemory) else {
        panic("The usable memory splits into more than 16 ranges.")
    }
    return usable
}
