/// PVH's `hvm_start_info` structure, which a PVH boot loader such as QEMU
/// passes on x86_64, and the memory map it points to. The layouts are from
/// Xen's `xen/include/public/arch-x86/hvm/start_info.h`.
///
/// Every address in it is checked against `readable` before it's read, so
/// a bad pointer is reported as an error rather than faulting. Values are
/// read one byte at a time, so the reader works at any alignment, and on
/// aarch64 with the MMU off, where the suites also run it.
enum StartInfo {
    // hvm_start_info fields, as byte offsets.
    private static let magicOffset = 0
    private static let versionOffset = 4
    private static let rsdpAddressOffset = 32
    private static let memoryMapAddressOffset = 40
    private static let memoryMapCountOffset = 48
    /// The size of version 1, the first with the memory map. Later
    /// versions only add fields after it.
    private static let size: UInt = 56

    /// "xEn3", with the top bit of the "E" set.
    static let magic: UInt32 = 0x336E_C578

    /// hvm_memmap_table_entry: addr (UInt64), size (UInt64), type (UInt32),
    /// reserved (UInt32).
    static let entrySize: UInt = 24

    /// The entry type for usable RAM, as in the E820 map.
    static let ramType: UInt32 = 1

    /// The usable RAM in the memory map of the `hvm_start_info` at
    /// `address`, in the order the boot loader gave it, with `start_info`
    /// and the map reserved, since they sit in RAM. Reserved, ACPI, and
    /// other entry types aren't RAM, so they're left out, as are ranges of
    /// size zero. `readable` is the memory the kernel can read without
    /// faulting.
    static func memory(at address: UInt, readable: Range<UInt>) throws(StartInfoError) -> BootMemory {
        guard address != 0 else {
            throw .missing
        }
        let info = try bytes(at: address, count: size, readable: readable, orThrow: .outOfReach)
        guard read32(info, at: magicOffset) == magic else {
            throw .badMagic
        }
        // Version 0 ends before the memory map fields.
        guard read32(info, at: versionOffset) >= 1 else {
            throw .noMemoryMap
        }
        let mapAddress = read64(info, at: memoryMapAddressOffset)
        let count = UInt(read32(info, at: memoryMapCountOffset))
        guard mapAddress != 0, count > 0, mapAddress <= UInt64(UInt.max) else {
            throw .noMemoryMap
        }
        // count is at most 2^32 - 1, so this can't overflow a 64-bit UInt.
        let table = try bytes(at: UInt(mapAddress), count: count * entrySize, readable: readable, orThrow: .memoryMapOutOfReach)

        var map = MemoryMap()
        for index in 0..<Int(count) {
            let entry = index * Int(entrySize)
            let start = read64(table, at: entry)
            let size = read64(table, at: entry + 8)
            guard read32(table, at: entry + 16) == ramType, size > 0 else {
                continue
            }
            guard start <= UInt64(UInt.max) - size else {
                throw .rangeOverflows
            }
            guard map.append(MemoryRange(start: UInt(start), size: UInt(size))) else {
                throw .tooManyMemoryRanges
            }
        }
        guard map.count > 0 else {
            throw .noRAM
        }
        // Both fit in readable, so neither runs past the address space.
        var reserved = ReservationList()
        _ = reserved.append(MemoryRange(start: address, size: size), "PVH start_info")
        _ = reserved.append(MemoryRange(start: UInt(mapAddress), size: count * entrySize), "PVH memory map")
        return BootMemory(ram: map, reserved: reserved)
    }

    /// The RSDP's address from the `hvm_start_info` at `address`, which
    /// `memory(at:readable:)` has already read, or 0 if the boot loader
    /// left it out, as QEMU does.
    static func rsdpAddress(at address: UInt, readable: Range<UInt>) throws(StartInfoError) -> UInt {
        let info = try bytes(at: address, count: size, readable: readable, orThrow: .outOfReach)
        let rsdp = read64(info, at: rsdpAddressOffset)
        return rsdp <= UInt64(UInt.max) ? UInt(rsdp) : 0
    }

    /// `count` bytes at `address`, if they all lie in `readable`.
    private static func bytes(
        at address: UInt,
        count: UInt,
        readable: Range<UInt>,
        orThrow error: StartInfoError,
    ) throws(StartInfoError) -> UnsafeRawBufferPointer {
        guard address >= readable.lowerBound, address < readable.upperBound,
            count <= readable.upperBound - address
        else {
            throw error
        }
        return UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: address), count: Int(count))
    }

    private static func read32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }

    private static func read64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
        UInt64(read32(bytes, at: offset)) | UInt64(read32(bytes, at: offset + 4)) << 32
    }
}

/// What's wrong with PVH's start_info, or what Osmium can't read in it.
enum StartInfoError: Error, Equatable {
    case missing
    case outOfReach
    case badMagic
    case noMemoryMap
    case memoryMapOutOfReach
    case rangeOverflows
    case noRAM
    case tooManyMemoryRanges

    var message: StaticString {
        switch self {
        case .missing: "The boot loader passed no start_info."
        case .outOfReach: "It's outside the memory the kernel has mapped."
        case .badMagic: "It doesn't start with the magic number 0x336ec578."
        case .noMemoryMap: "It has no memory map, which needs version 1 or newer."
        case .memoryMapOutOfReach: "Its memory map is outside the memory the kernel has mapped."
        case .rangeOverflows: "A range runs past the end of the address space."
        case .noRAM: "Its memory map has no usable RAM."
        case .tooManyMemoryRanges: "Its memory map has more than 16 RAM ranges."
        }
    }
}

/// Reads the RAM, and what start_info itself uses, from PVH's start_info at
/// `address`, and panics, saying why, if it can't.
func readMemoryMap(startInfoAt address: UInt, readable: Range<UInt>) -> BootMemory {
    do throws(StartInfoError) {
        return try StartInfo.memory(at: address, readable: readable)
    } catch {
        panic("Can't read PVH's start_info.") {
            Console.write("  ")
            Console.write(error.message)
            Console.write("\n  start_info at ")
            Console.write(hex: address)
            Console.write("\n")
        }
    }
}
