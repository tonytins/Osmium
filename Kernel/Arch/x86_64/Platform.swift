/// The x86_64 side of the platform contract in `Kernel/Arch/README.md`,
/// for QEMU's q35 machine.
enum Platform {
    static let architecture: StaticString = "x86_64"
    static let machine: StaticString = "QEMU q35"

    /// Boot.S identity-maps the first 1 GiB, in 2 MiB pages except the
    /// first 4 MiB, which are in 4 KiB pages so the stacks' guard pages
    /// inside the kernel image can be left out.
    static let mappedMemory: Range<UInt> = 0..<0x4000_0000

    /// 16 GiB: the page table pool in Boot.S has a page directory for
    /// each GiB up to here.
    static let memoryLimit: UInt = 0x4_0000_0000

    /// The local APIC's registers, mapped uncached. `start` sets it.
    nonisolated(unsafe) private(set) static var localAPIC: UInt = 0

    /// Reads the RAM from PVH's start_info, whose address QEMU passed in
    /// ebx, maps the local APIC, which interrupts need, and reads the
    /// cores from ACPI's MADT. Boot.S has already stopped if the CPU has no
    /// long mode.
    ///
    /// The first 1 MiB is reserved as well. The PC keeps the real-mode
    /// interrupt table, the BIOS data area, and the EBDA there, which the
    /// memory map doesn't always mark, and page 0 stays unused so a null
    /// pointer is never valid memory.
    static func start(bootArgument: UInt) -> BootMemory {
        var memory = readMemoryMap(startInfoAt: bootArgument, readable: mappedMemory)
        // start_info reserves two ranges of the list's 16, so there's room.
        _ = memory.reserved.append(MemoryRange(start: 0, size: 0x10_0000), "first 1 MiB, for the BIOS")
        localAPIC = mapLocalAPIC()
        mapIOAPIC()
        Cores.record(readCores(startInfoAt: bootArgument))
        return memory
    }

    /// Where section 5.2.5.1 of the ACPI Specification has the operating
    /// system look for the RSDP when the boot loader doesn't pass it: the
    /// EBDA, whose segment the BIOS data area keeps at 0x40E, and the
    /// BIOS's read-only memory at 0xE0000 to 0xFFFFF.
    private static let biosDataEBDASegment: UInt = 0x40E
    private static let biosReadOnlyMemory: Range<UInt> = 0xE_0000..<0x10_0000

    /// The cores in ACPI's MADT, found through start_info's RSDP or, as
    /// QEMU leaves that out, by searching the BIOS's memory for it. Panics,
    /// saying why, if they can't be read.
    private static func readCores(startInfoAt address: UInt) -> CoreList {
        var rsdp = (try? StartInfo.rsdpAddress(at: address, readable: mappedMemory)) ?? 0
        if rsdp == 0 {
            // The segment is a 16-bit value in real-mode units of 16 bytes.
            let segment = UInt(UnsafePointer<UInt16>(bitPattern: biosDataEBDASegment)!.pointee)
            let ebda = segment << 4
            if ebda >= 0x400, ebda < biosReadOnlyMemory.lowerBound {
                rsdp = ACPI.findRSDP(in: ebda..<min(ebda + 1024, biosReadOnlyMemory.lowerBound)) ?? 0
            }
        }
        if rsdp == 0 {
            rsdp = ACPI.findRSDP(in: biosReadOnlyMemory) ?? 0
        }
        do throws(ACPIError) {
            return try ACPI.cores(rsdpAt: rsdp, boot: UInt(arch_core_hardware_id()), reach: reachTable)
        } catch {
            panic("Can't read the cores from ACPI's tables.") {
                Console.write("  ")
                Console.write(error.message)
                Console.write("\n  RSDP at ")
                Console.write(hex: rsdp)
                Console.write("\n")
            }
        }
    }

    /// Makes `range`, an ACPI table, readable: it's either in the boot map,
    /// or mapped here as cached memory, in 2 MiB pages, below
    /// `memoryLimit`. The tables are in RAM the memory map marks as ACPI's,
    /// which `mapRAM` leaves out.
    private static func reachTable(_ range: MemoryRange) -> Bool {
        if range.start >= mappedMemory.lowerBound, range.end <= mappedMemory.upperBound {
            return true
        }
        guard range.end <= memoryLimit else {
            return false
        }
        var page = range.start & ~(largePageSize - 1)
        defer { arch_page_tables_changed() }
        while page < range.end {
            guard map(page, flags: cachedPage) else {
                return false
            }
            page += largePageSize
        }
        return true
    }

    /// Maps the 2 MiB page holding the I/O APIC's registers, at
    /// `IOAPIC.base`, uncached. `startInterrupts` checks one is there.
    private static func mapIOAPIC() {
        guard map(IOAPIC.base & ~(largePageSize - 1), flags: uncachedPage) else {
            panic("The page table pool ran out before the I/O APIC was mapped.")
        }
        arch_page_tables_changed()
    }

    /// Maps the 2 MiB page holding the local APIC's registers, uncached,
    /// and returns their address, or panics saying why it can't. CPUID
    /// leaf 1's EDX bit 9 says there's an APIC, and the IA32_APIC_BASE MSR
    /// (0x1B) has its base in bits 51:12 (Intel SDM Vol. 3A, section
    /// 11.4.4).
    private static func mapLocalAPIC() -> UInt {
        guard cpuid_edx(1) & (1 << 9) != 0 else {
            panic("This CPU has no local APIC, which Osmium needs for interrupts.")
        }
        let base = UInt(msr_read(0x1B) & 0x000F_FFFF_FFFF_F000)
        // The boot map maps its first 1 GiB as cached memory, which device
        // registers can't be.
        guard base >= mappedMemory.upperBound, base < memoryLimit else {
            panic("The local APIC's registers are inside the boot map or past the page tables' limit.") {
                Console.write("  at ")
                Console.write(hex: base)
                Console.write("\n")
            }
        }
        let page = base & ~(largePageSize - 1)
        guard map(page, flags: uncachedPage) else {
            panic("The page table pool ran out before the local APIC was mapped.")
        }
        arch_page_tables_changed()
        return base
    }

    /// Maps `range` one to one as cached memory, with 2 MiB pages, and
    /// returns where mapping stopped: `range.end`, or earlier if the page
    /// table pool ran out. `range` is in whole 2 MiB pages, outside the
    /// boot map and below `memoryLimit`. Anything already mapped is left
    /// as it is.
    static func mapRAM(_ range: MemoryRange) -> UInt {
        var address = range.start
        defer { arch_page_tables_changed() }
        while address < range.end {
            guard map(address, flags: cachedPage) else {
                return address
            }
            address += largePageSize
        }
        return address
    }

    /// Maps the 2 MiB page at `address` in the boot map's page directory
    /// pointer table, taking a page directory from the pool if its GiB
    /// has none. Returns false if the pool is empty.
    private static func map(_ address: UInt, flags: UInt64) -> Bool {
        let directoryPointers = UnsafeMutablePointer<UInt64>(bitPattern: boot_page_table_address())!
        let index = Int(address >> 30)
        var entry = directoryPointers[index]
        if entry & present == 0 {
            guard let table = pageTablePool.take() else {
                return false
            }
            entry = UInt64(table) | present | writable
            directoryPointers[index] = entry
        }
        let directory = UnsafeMutablePointer<UInt64>(bitPattern: UInt(entry & addressMask))!
        let directoryIndex = Int((address >> 21) & 511)
        if directory[directoryIndex] & present == 0 {
            directory[directoryIndex] = UInt64(address) | flags
        }
        return true
    }

    // Page table entry bits (Intel SDM Vol. 3A, section 4.5): present (0),
    // writable (1), PWT and PCD (3 and 4), which together make a page
    // uncached under the default PAT, and PS (7), which makes a page
    // directory entry a 2 MiB page.
    private static let present: UInt64 = 1 << 0
    private static let writable: UInt64 = 1 << 1
    private static let cachedPage: UInt64 = present | writable | (1 << 7)
    private static let uncachedPage: UInt64 = cachedPage | (1 << 3) | (1 << 4)
    /// An entry's physical address, bits 51:12.
    private static let addressMask: UInt64 = 0x000F_FFFF_FFFF_F000

    /// Writes one byte to the COM1 serial port (I/O port 0x3F8), waiting
    /// until the 16550 UART can take it: line status register 0x3FD, bit 5
    /// (THRE, transmit holding register empty).
    static func write(_ byte: UInt8) {
        while port_read8(0x3FD) & (1 << 5) == 0 {}
        port_write8(0x3F8, byte)
    }

    // COM1's 16550 registers, from the PC16550D datasheet.
    private static let receiveBuffer: UInt16 = 0x3F8          // RBR, with DLAB clear
    private static let interruptEnable: UInt16 = 0x3F9        // IER, with DLAB clear
    private static let lineControl: UInt16 = 0x3FB            // LCR
    private static let modemControl: UInt16 = 0x3FC           // MCR
    private static let lineStatus: UInt16 = 0x3FD             // LSR

    /// Turns on COM1's received-data interrupt, so each byte that arrives
    /// reaches `Console.received(_:)`. Call it once, after
    /// `startInterrupts()` and `Console.prepareInput()`. Bytes that
    /// arrived before are taken now.
    static func startSerialInput() {
        withInterruptsDisabled {
            // LCR bit 7 (DLAB) clear, so 0x3F8 and 0x3F9 are RBR and IER.
            port_write8(lineControl, port_read8(lineControl) & ~(1 << 7))
            // FCR stays as the firmware left it: changing its FIFO enable
            // bit clears the receive buffer, losing whatever arrived during
            // boot. Every byte raises the interrupt either way.
            // MCR bit 3, OUT2, which a PC needs to let COM1's interrupt
            // out to its line.
            port_write8(modemControl, port_read8(modemControl) | (1 << 3))
            // IER bit 0: received data available.
            port_write8(interruptEnable, 1 << 0)
            receiveSerialInput()
        }
    }

    /// Hands every byte waiting in COM1 to the console, which also clears
    /// its received-data interrupt. Called from `arch_interrupt` for
    /// `com1Vector`. LSR bit 0 (DR) says a byte is waiting.
    static func receiveSerialInput() {
        while port_read8(lineStatus) & (1 << 0) != 0 {
            Console.received(port_read8(receiveBuffer))
        }
    }

    /// Enters ACPI sleep state S5 by writing SLP_EN (bit 13) with SLP_TYP 0
    /// to the PM1a control register (ACPI spec section 4.8.3.2.1). The
    /// values fit QEMU's q35 machine with SeaBIOS, which puts the PM
    /// registers at 0x600 and declares S5 as SLP_TYP 0. Other machines need
    /// both read from the ACPI tables.
    ///
    /// QEMU powers off a moment after the write, not during it, so wait in
    /// `halt()` rather than treat the next instruction as a failure.
    static func powerOff() -> Never {
        port_write16(0x604, 1 << 13)
        halt()
    }

    /// Stops QEMU through its isa-debug-exit device at port 0xF4, for test
    /// kernels. QEMU exits with `(status << 1) | 1`, so status 0 becomes 1.
    /// Needs QEMU_TEST_FLAGS from arch.mk, which add the device; without
    /// it, the write does nothing and the kernel halts.
    static func exitQEMU(status: UInt8) -> Never {
        port_write8(0xF4, status)
        halt()
    }

    static func halt() -> Never {
        arch_halt()
    }
}
