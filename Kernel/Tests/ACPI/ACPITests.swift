/// The ACPI reader, on tables each test builds in the scratch memory with
/// one thing changed, and, on x86_64, on QEMU's own.
enum Suite {
    static let name: StaticString = "ACPI"

    static func run(_ run: inout TestRun) {
        #if arch(x86_64)
        run.test("reads QEMU's own tables") { context in
            // arch.mk boots QEMU with -smp 4, and SeaBIOS puts the RSDP in
            // the BIOS's read-only memory.
            guard let rsdp = ACPI.findRSDP(in: 0xE_0000..<0x10_0000) else {
                context.expect(false, "an RSDP in the BIOS's memory")
                return
            }
            let cores = try? ACPI.cores(rsdpAt: rsdp, boot: UInt(arch_core_hardware_id()), reach: { _ in true })
            context.expect(cores?.count == 4, "four cores")
        }
        #endif

        run.test("reads the cores through the XSDT") { context in
            let cores = try? read(Tables())
            context.expect(cores?.listed == 3 && cores?.count == 3, "three enabled, the I/O APIC and the disabled one left out")
            context.expect(cores?[0] == 0 && cores?[1] == 1 && cores?[2] == 0x100, "local APIC IDs, and an x2APIC ID")
        }
        run.test("reads the cores through the RSDT") { context in
            var acpi1 = Tables()
            acpi1.revision = 0
            context.expect((try? read(acpi1))?.count == 3, "ACPI 1.0, which has only the RSDT")
            var noXSDT = Tables()
            noXSDT.givesXSDT = false
            context.expect((try? read(noXSDT))?.count == 3, "ACPI 2.0 with no XSDT address")
        }
        run.test("puts the boot core first") { context in
            let cores = try? read(Tables(), boot: 0x100)
            context.expect(cores?[0] == 0x100 && cores?[1] == 0 && cores?[2] == 1, "the boot core, then the rest")
        }
        run.test("finds the RSDP on a 16-byte boundary") { context in
            let rsdp = Tables().build()
            let area = rsdp - 0x30..<rsdp + 0x40
            context.expect(ACPI.findRSDP(in: area) == rsdp, "found")
            context.expect(ACPI.findRSDP(in: rsdp + 1..<rsdp + 0x40) == nil, "not searched off a boundary")
            context.expect(ACPI.findRSDP(in: rsdp..<rsdp + 19) == nil, "not in an area too short to hold it")
            put8(rsdp + 8, read8(rsdp + 8) &+ 1)
            context.expect(ACPI.findRSDP(in: area) == nil, "not with a wrong checksum")
        }

        run.test("refuses a missing or broken RSDP") { context in
            context.expect(error(0) == .noRSDP, "address 0")
            let signature = Tables().build()
            put8(signature, UInt8(ascii: "X"))
            context.expect(error(signature) == .badSignature, "the wrong signature")
            let checksum = Tables().build()
            put8(checksum + 8, read8(checksum + 8) &+ 1)
            context.expect(error(checksum) == .badChecksum, "the first checksum")
            let extended = Tables().build()
            put8(extended + 32, read8(extended + 32) &+ 1)
            context.expect(error(extended) == .badChecksum, "the extended checksum")
        }
        run.test("refuses broken tables") { context in
            var wrongRoot = Tables()
            wrongRoot.rootSignature = "FACP"
            context.expect(error(wrongRoot.build()) == .badSignature, "a root table that isn't an XSDT")
            let checksum = Tables().build()
            put8(Tables.madt + 9, read8(Tables.madt + 9) &+ 1)
            context.expect(error(checksum) == .badChecksum, "the MADT's checksum")
            var noMADT = Tables()
            noMADT.listsMADT = false
            context.expect(error(noMADT.build()) == .noMADT, "a root table without the MADT")
            var short = Tables()
            short.madtLength = 20
            context.expect(error(short.build()) == .malformed, "shorter than its header")
            var long = Tables()
            long.madtLength = UInt32(ACPI.maximumTableSize + 1)
            context.expect(error(long.build()) == .malformed, "longer than any MADT")
            var noFlags = Tables()
            noFlags.madtLength = 40
            context.expect(error(noFlags.build()) == .malformed, "a MADT too short for its flags")
            context.expect(error(Tables().build(), reach: { _ in false }) == .outOfReach, "out of reach")
        }
        run.test("refuses broken structures in the MADT") { context in
            var zero = Tables()
            zero.structures = [0, 0]
            context.expect(error(zero.build()) == .malformed, "a structure of length 0")
            var past = Tables()
            past.structures = Tables.localAPIC(id: 0) + [0, 9, 0, 1]
            context.expect(error(past.build()) == .malformed, "a structure running past the end")
            var short = Tables()
            short.structures = [0, 6, 0, 0, 1, 0]
            context.expect(error(short.build()) == .malformed, "a local APIC too short for its flags")
            var shortX2 = Tables()
            shortX2.structures = [9, 12, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0]
            context.expect(error(shortX2.build()) == .malformed, "an x2APIC too short for its flags")
        }
        run.test("refuses a MADT without the boot core") { context in
            var duplicate = Tables()
            duplicate.structures = Tables.localAPIC(id: 0) + Tables.localAPIC(id: 0)
            context.expect(error(duplicate.build()) == .duplicateCore, "the same core twice")
            var disabled = Tables()
            disabled.structures = Tables.localAPIC(id: 0, enabled: false)
            context.expect(error(disabled.build()) == .noCores, "no enabled core")
            context.expect(error(Tables().build(), boot: 2) == .bootCoreNotListed, "a disabled boot core")
        }
    }

    // MARK: - Reading

    private static func read(_ tables: Tables, boot: UInt = 0) throws(ACPIError) -> CoreList {
        try ACPI.cores(rsdpAt: tables.build(), boot: boot, reach: { _ in true })
    }

    private static func error(_ rsdp: UInt, boot: UInt = 0, reach: (MemoryRange) -> Bool = { _ in true }) -> ACPIError? {
        do throws(ACPIError) {
            _ = try ACPI.cores(rsdpAt: rsdp, boot: boot, reach: reach)
            return nil
        } catch {
            return error
        }
    }

    // MARK: - Building tables

    /// ACPI tables, as section 5.2 of the ACPI Specification 6.5 lays
    /// them out, built in the scratch memory: an RSDP, an RSDT and an XSDT
    /// each listing a FADT, which the reader skips, then the MADT.
    private struct Tables {
        /// Where each table goes. The RSDP is on a 16-byte boundary, as the
        /// BIOS's must be.
        static var rsdp: UInt { (fixture_scratch_address() + 0x40) & ~15 }
        static var rsdt: UInt { rsdp + 0x100 }
        static var xsdt: UInt { rsdp + 0x200 }
        static var fadt: UInt { rsdp + 0x300 }
        static var madt: UInt { rsdp + 0x400 }

        var revision: UInt8 = 2
        var givesXSDT = true
        var rootSignature: StaticString = "XSDT"
        var listsMADT = true
        /// The MADT's length, if not the length of what's in it.
        var madtLength: UInt32?
        /// The MADT's interrupt controller structures: local APICs 0 and
        /// 1, an I/O APIC, a disabled local APIC 2, and x2APIC 0x100.
        var structures: [UInt8] = localAPIC(id: 0) + ioAPIC + localAPIC(id: 1) + localAPIC(id: 2, enabled: false)
            + localX2APIC(id: 0x100)

        /// Processor Local APIC Structure (section 5.2.12.2).
        static func localAPIC(id: UInt8, enabled: Bool = true) -> [UInt8] {
            [0, 8, id, id, enabled ? 1 : 0, 0, 0, 0]
        }

        /// Processor Local x2APIC Structure (section 5.2.12.12).
        static func localX2APIC(id: UInt32, enabled: Bool = true) -> [UInt8] {
            [9, 16, 0, 0] + le32(id) + [enabled ? 1 : 0, 0, 0, 0] + le32(id)
        }

        /// I/O APIC Structure (section 5.2.12.3), at q35's address.
        static let ioAPIC: [UInt8] = [1, 12, 0, 0] + le32(0xFEC0_0000) + le32(0)

        /// Writes the tables and returns the RSDP's address.
        func build() -> UInt {
            let scratch = UnsafeMutableRawBufferPointer(
                start: UnsafeMutableRawPointer(bitPattern: fixture_scratch_address()),
                count: fixture_scratch_size(),
            )
            scratch.initializeMemory(as: UInt8.self, repeating: 0)

            // The RSDP (section 5.2.5.3).
            Suite.write("RSD PTR ", at: Self.rsdp)
            Suite.write("OSMIUM", at: Self.rsdp + 9)
            Suite.put8(Self.rsdp + 15, revision)
            Suite.put32(Self.rsdp + 16, UInt32(Self.rsdt))
            Suite.put32(Self.rsdp + 20, 36)
            Suite.put64(Self.rsdp + 24, givesXSDT ? UInt64(Self.xsdt) : 0)
            fixChecksum(Self.rsdp, length: 20, at: 8)
            fixChecksum(Self.rsdp, length: 36, at: 32)

            var listed = [Self.fadt]
            if listsMADT {
                listed.append(Self.madt)
            }
            header("RSDT", at: Self.rsdt, length: 36 + 4 * UInt32(listed.count))
            header(rootSignature, at: Self.xsdt, length: 36 + 8 * UInt32(listed.count))
            for (index, table) in listed.enumerated() {
                Suite.put32(Self.rsdt + 36 + UInt(index) * 4, UInt32(table))
                Suite.put64(Self.xsdt + 36 + UInt(index) * 8, UInt64(table))
            }
            fixChecksum(Self.rsdt, length: 36 + 4 * UInt(listed.count), at: 9)
            fixChecksum(Self.xsdt, length: 36 + 8 * UInt(listed.count), at: 9)

            header("FACP", at: Self.fadt, length: 36)
            fixChecksum(Self.fadt, length: 36, at: 9)

            // The MADT (section 5.2.12): the local APIC's address, flags,
            // then the structures.
            let length = madtLength ?? UInt32(44 + structures.count)
            header("APIC", at: Self.madt, length: length)
            Suite.put32(Self.madt + 36, 0xFEE0_0000)
            Suite.put32(Self.madt + 40, 1)
            for (index, byte) in structures.enumerated() {
                Suite.put8(Self.madt + 44 + UInt(index), byte)
            }
            if length >= 36, UInt(length) <= 0x1000 {
                fixChecksum(Self.madt, length: UInt(length), at: 9)
            }
            return Self.rsdp
        }

        /// A table header (section 5.2.6): signature, length, revision 1,
        /// and an OEM ID.
        private func header(_ signature: StaticString, at address: UInt, length: UInt32) {
            Suite.write(signature, at: address)
            Suite.put32(address + 4, length)
            Suite.put8(address + 8, 1)
            Suite.write("OSMIUM", at: address + 10)
        }

        /// Sets the byte at `offset` so the `length` bytes at `address` sum
        /// to 0, modulo 256.
        private func fixChecksum(_ address: UInt, length: UInt, at offset: UInt) {
            Suite.put8(address + offset, 0)
            var sum: UInt8 = 0
            for index in 0..<length {
                sum &+= Suite.read8(address + index)
            }
            Suite.put8(address + offset, 0 &- sum)
        }

        private static func le32(_ value: UInt32) -> [UInt8] {
            [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> UInt32($0)) }
        }
    }

    // MARK: - Bytes in the scratch memory

    private static func read8(_ address: UInt) -> UInt8 {
        UnsafePointer<UInt8>(bitPattern: address)!.pointee
    }

    private static func put8(_ address: UInt, _ value: UInt8) {
        UnsafeMutablePointer<UInt8>(bitPattern: address)!.pointee = value
    }

    private static func put32(_ address: UInt, _ value: UInt32) {
        for index in 0..<4 {
            put8(address + UInt(index), UInt8(truncatingIfNeeded: value >> UInt32(index * 8)))
        }
    }

    private static func put64(_ address: UInt, _ value: UInt64) {
        put32(address, UInt32(truncatingIfNeeded: value))
        put32(address + 4, UInt32(truncatingIfNeeded: value >> 32))
    }

    private static func write(_ text: StaticString, at address: UInt) {
        text.withUTF8Buffer { bytes in
            for index in 0..<bytes.count {
                put8(address + UInt(index), bytes[index])
            }
        }
    }
}
