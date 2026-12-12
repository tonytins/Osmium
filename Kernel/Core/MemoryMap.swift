/// A range of physical memory.
struct MemoryRange: Equatable {
    var start: UInt
    var size: UInt

    /// The first address after the range. `MemoryMap` only holds ranges
    /// that end within the address space.
    var end: UInt { start + size }
}

/// The RAM the boot loader reported, as up to `capacity` ranges in the
/// order it gave them. The capacity is fixed because there's no heap.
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
