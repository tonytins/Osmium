/// ACPI's tables (the ACPI Specification 6.5, chapter 5), as far as
/// Osmium reads them: the RSDP, the RSDT or XSDT it points to, and the
/// MADT, which lists the processors' local APICs.
///
/// Every table is checked against `reach` before it's read, and its
/// checksum and lengths before they're trusted, so a corrupt table is
/// reported as an error rather than read out of bounds. Values are read one
/// byte at a time, so the reader works at any alignment. Nothing here
/// allocates.
enum ACPI {
    /// Every ACPI table starts with this header (section 5.2.6): a 4-byte
    /// signature, then its length, in bytes, at offset 4.
    static let headerSize: UInt = 36

    /// The largest table accepted, far more than a MADT for `Cores.capacity`
    /// cores needs, so a corrupt length isn't followed far.
    static let maximumTableSize: UInt = 64 * 1024

    /// The RSDP's size in ACPI 1.0 (revision 0), which the first checksum
    /// covers, and from 2.0 (revision 2), which adds the XSDT's address and
    /// the extended checksum over all of it (section 5.2.5.3).
    static let rsdpSizeVersion1: UInt = 20
    static let rsdpSizeVersion2: UInt = 36

    // MADT (section 5.2.12): the interrupt controller structures start
    // after the local APIC address (36) and flags (40).
    private static let madtEntriesOffset: UInt = 44
    /// Processor Local APIC Structure (section 5.2.12.2): APIC ID at 3,
    /// flags at 4.
    private static let localAPICType: UInt8 = 0
    /// Processor Local x2APIC Structure (section 5.2.12.12): x2APIC ID at
    /// 4, flags at 8.
    private static let localX2APICType: UInt8 = 9
    /// Local APIC flags (table 5.23): bit 0, Enabled.
    private static let enabled: UInt32 = 1 << 0

    /// The RSDP's address, from 16-byte boundaries in `area`, as section
    /// 5.2.5.1 has the operating system search the BIOS's memory: the
    /// first 1 KiB of the EBDA and 0xE0000 to 0xFFFFF. Returns nil if none
    /// is there, signature and checksum both. `area` must be readable.
    static func findRSDP(in area: Range<UInt>) -> UInt? {
        var address = (area.lowerBound + 15) & ~15
        while address < area.upperBound, area.upperBound - address >= rsdpSizeVersion1 {
            let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: address), count: Int(rsdpSizeVersion1))
            if matches(bytes, at: 0, "RSD PTR "), sum(bytes) == 0 {
                return address
            }
            address += 16
        }
        return nil
    }

    /// The enabled cores in the MADT that the RSDP at `rsdp` leads to, by
    /// APIC ID. `boot` is the APIC ID of the core the kernel booted on,
    /// which must be among them. `reach` makes a range readable, or
    /// returns false if it can't be.
    static func cores(rsdpAt rsdp: UInt, boot: UInt, reach: (MemoryRange) -> Bool) throws(ACPIError) -> CoreList {
        let madt = try table(signed: "APIC", rsdpAt: rsdp, reach: reach)
        guard UInt(madt.count) >= madtEntriesOffset else {
            throw .malformed
        }
        var list = CoreList(boot: boot)
        var offset = Int(madtEntriesOffset)
        while offset < madt.count {
            // Each structure starts with its type and its length, which
            // includes those two bytes.
            guard madt.count - offset >= 2 else {
                throw .malformed
            }
            let type = madt[offset]
            let length = Int(madt[offset + 1])
            guard length >= 2, length <= madt.count - offset else {
                throw .malformed
            }
            var id: UInt?
            if type == localAPICType {
                guard length >= 8 else {
                    throw .malformed
                }
                if read32(madt, at: offset + 4) & enabled != 0 {
                    id = UInt(madt[offset + 3])
                }
            } else if type == localX2APICType {
                guard length >= 16 else {
                    throw .malformed
                }
                if read32(madt, at: offset + 8) & enabled != 0 {
                    id = UInt(read32(madt, at: offset + 4))
                }
            }
            if let id {
                guard list.append(id) else {
                    throw .duplicateCore
                }
            }
            offset += length
        }
        guard list.listed > 0 else {
            throw .noCores
        }
        guard list.hasBoot else {
            throw .bootCoreNotListed
        }
        return list
    }

    /// The table with `signature` that the RSDP at `rsdp` leads to,
    /// through the XSDT if the RSDP has one and the RSDT if not.
    private static func table(signed signature: StaticString, rsdpAt rsdp: UInt, reach: (MemoryRange) -> Bool) throws(ACPIError) -> UnsafeRawBufferPointer {
        guard rsdp != 0 else {
            throw .noRSDP
        }
        let first = try bytes(at: rsdp, count: rsdpSizeVersion1, reach: reach)
        guard matches(first, at: 0, "RSD PTR ") else {
            throw .badSignature
        }
        guard sum(first) == 0 else {
            throw .badChecksum
        }
        // Revision 0 is ACPI 1.0, which has only the RSDT; 2 and later add
        // the XSDT.
        var root: UInt
        var entrySize: UInt
        if first[15] >= 2 {
            let whole = try bytes(at: rsdp, count: rsdpSizeVersion2, reach: reach)
            guard sum(whole) == 0 else {
                throw .badChecksum
            }
            root = UInt(read64(whole, at: 24))
            entrySize = 8
            if root == 0 {
                root = UInt(read32(whole, at: 16))
                entrySize = 4
            }
        } else {
            root = UInt(read32(first, at: 16))
            entrySize = 4
        }

        let rootTable = try table(at: root, reach: reach)
        guard matches(rootTable, at: 0, entrySize == 8 ? "XSDT" : "RSDT") else {
            throw .badSignature
        }
        let entries = (UInt(rootTable.count) - headerSize) / entrySize
        for index in 0..<entries {
            let offset = Int(headerSize + index * entrySize)
            let address = entrySize == 8 ? UInt(read64(rootTable, at: offset)) : UInt(read32(rootTable, at: offset))
            let header = try bytes(at: address, count: headerSize, reach: reach)
            if matches(header, at: 0, signature) {
                return try table(at: address, reach: reach)
            }
        }
        throw .noMADT
    }

    /// The whole table at `address`, once its length and checksum are
    /// checked.
    private static func table(at address: UInt, reach: (MemoryRange) -> Bool) throws(ACPIError) -> UnsafeRawBufferPointer {
        let header = try bytes(at: address, count: headerSize, reach: reach)
        let length = UInt(read32(header, at: 4))
        guard length >= headerSize, length <= maximumTableSize else {
            throw .malformed
        }
        let table = try bytes(at: address, count: length, reach: reach)
        guard sum(table) == 0 else {
            throw .badChecksum
        }
        return table
    }

    /// `count` bytes at `address`, once `reach` has made them readable.
    private static func bytes(at address: UInt, count: UInt, reach: (MemoryRange) -> Bool) throws(ACPIError) -> UnsafeRawBufferPointer {
        guard address != 0, address <= UInt.max - count, reach(MemoryRange(start: address, size: count)) else {
            throw .outOfReach
        }
        return UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: address), count: Int(count))
    }

    /// The bytes' sum, modulo 256, which is 0 for a table whose checksum
    /// is right (section 5.2.6).
    private static func sum(_ bytes: UnsafeRawBufferPointer) -> UInt8 {
        var total: UInt8 = 0
        for byte in bytes {
            total &+= byte
        }
        return total
    }

    private static func matches(_ bytes: UnsafeRawBufferPointer, at offset: Int, _ text: StaticString) -> Bool {
        text.withUTF8Buffer { expected in
            guard bytes.count - offset >= expected.count else {
                return false
            }
            for index in 0..<expected.count where bytes[offset + index] != expected[index] {
                return false
            }
            return true
        }
    }

    private static func read32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }

    private static func read64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
        UInt64(read32(bytes, at: offset)) | UInt64(read32(bytes, at: offset + 4)) << 32
    }
}

/// What's wrong with ACPI's tables, or what Osmium can't read in them.
enum ACPIError: Error, Equatable {
    case noRSDP
    case outOfReach
    case badSignature
    case badChecksum
    case malformed
    case noMADT
    case noCores
    case duplicateCore
    case bootCoreNotListed

    var message: StaticString {
        switch self {
        case .noRSDP: "There's no RSDP, in start_info or the BIOS's memory."
        case .outOfReach: "A table isn't in memory the kernel can map."
        case .badSignature: "The RSDP, or the root table it points to, has the wrong signature."
        case .badChecksum: "A table's checksum is wrong."
        case .malformed: "A table's length, or a structure in the MADT, is malformed."
        case .noMADT: "The root table lists no MADT."
        case .noCores: "The MADT lists no enabled core."
        case .duplicateCore: "The MADT lists the same core twice."
        case .bootCoreNotListed: "The MADT doesn't list the core the kernel booted on."
        }
    }
}
