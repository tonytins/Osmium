/// The x86_64 side of the platform contract in `Kernel/Arch/README.md`,
/// for QEMU's q35 machine.
enum Platform {
    static let architecture: StaticString = "x86_64"
    static let machine: StaticString = "QEMU q35"

    /// Boot.S identity-maps the first 1 GiB, so that's all the kernel can
    /// reach without a page fault.
    static let mappedMemory: Range<UInt> = 0..<0x4000_0000

    /// Reads the RAM from PVH's start_info, whose address QEMU passed in
    /// ebx. There's no CPU state left to check: Boot.S stops before Swift
    /// if the CPU has no long mode, and the kernel can't reach this point
    /// any other way.
    ///
    /// The first 1 MiB is reserved as well. The PC keeps the real-mode
    /// interrupt table, the BIOS data area, and the EBDA there, which the
    /// memory map doesn't always mark, and page 0 stays unused so a null
    /// pointer is never valid memory.
    static func start(bootArgument: UInt) -> BootMemory {
        var memory = readMemoryMap(startInfoAt: bootArgument, readable: mappedMemory)
        // start_info reserves two ranges of the list's 16, so there's room.
        _ = memory.reserved.append(MemoryRange(start: 0, size: 0x10_0000), "first 1 MiB, for the BIOS")
        return memory
    }

    /// Writes one byte to the COM1 serial port (I/O port 0x3F8), waiting
    /// until the 16550 UART can take it: line status register 0x3FD, bit 5
    /// (THRE, transmit holding register empty).
    static func write(_ byte: UInt8) {
        while port_read8(0x3FD) & (1 << 5) == 0 {}
        port_write8(0x3F8, byte)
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
