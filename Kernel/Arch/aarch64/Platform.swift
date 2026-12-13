/// The aarch64 side of the platform contract in `Kernel/Arch/README.md`,
/// for QEMU's virt machine.
enum Platform {
    static let architecture: StaticString = "aarch64"
    static let machine: StaticString = "QEMU virt"

    /// The PL011 UART the console writes to. Until `start` reads the
    /// device tree, it's where QEMU's virt machine puts the UART, so a
    /// panic before then can still be reported.
    nonisolated(unsafe) private static var uartAddress: UInt = 0x0900_0000

    /// The interrupt the console's UART raises, from the device tree.
    /// `start` sets it, and `startInterrupts` routes it.
    nonisolated(unsafe) private(set) static var consoleInterrupt = DeviceInterrupt(id: 0, isEdgeTriggered: false)

    /// The RAM Boot.S's boot map covers: the first 1 GiB of RAM on QEMU's
    /// virt machine, except the stacks' guard pages inside the kernel
    /// image. The map is an identity map, so these are also the virtual
    /// addresses.
    static let mappedMemory: Range<UInt> = 0x4000_0000..<0x8000_0000

    /// The 39-bit addresses the page tables use (TCR_EL1.T0SZ of 25 in
    /// Boot.S) reach 512 GiB.
    static let memoryLimit: UInt = 0x80_0000_0000

    /// The device memory the boot map covers: everything below RAM, where
    /// QEMU's virt machine puts its devices.
    static let deviceMemory: Range<UInt> = 0..<0x4000_0000

    /// Checks the kernel runs at EL1, which it assumes throughout, then
    /// reads the memory, what's reserved, the console's UART, the GIC, and
    /// the cores from the device tree whose address QEMU passed in x0. The tree must
    /// be in the RAM the boot map covers, and the UART and the GIC in its
    /// device memory.
    static func start(bootArgument: UInt) -> BootMemory {
        guard arch_current_el() == 1 else {
            panic("The kernel started above EL1. Boot QEMU without virtualization=on or secure=on.") {
                Console.write("  at EL")
                Console.write(decimal: UInt(arch_current_el()))
                Console.write("\n")
            }
        }
        let machine = describeMachine(
            deviceTreeAt: bootArgument,
            MachineRequirements(
                console: "arm,pl011",
                interruptController: "arm,cortex-a15-gic",
                readable: mappedMemory,
                devices: deviceMemory,
                bootCore: UInt(arch_core_hardware_id()),
            ),
        )
        Cores.record(machine.cores)
        uartAddress = machine.consoleAddress
        consoleInterrupt = machine.consoleInterrupt
        GIC.distributor = machine.interruptController.first.start
        GIC.cpuInterface = machine.interruptController.second.start
        return machine.memory
    }

    /// Writes one byte to the PL011 UART, waiting while its transmit FIFO is
    /// full. Registers are from the PL011 Technical Reference Manual:
    /// UARTDR at offset 0x00, and UARTFR at 0x18 with TXFF in bit 5.
    static func write(_ byte: UInt8) {
        while mmio_read32(uartAddress + 0x18) & (1 << 5) != 0 {}
        mmio_write32(uartAddress, UInt32(byte))
    }

    // PL011 receive registers, from its Technical Reference Manual.
    private static let uartFlags: UInt = 0x18                // UARTFR
    private static let uartControl: UInt = 0x30              // UARTCR
    private static let interruptMask: UInt = 0x38            // UARTIMSC
    private static let interruptClear: UInt = 0x44           // UARTICR
    /// UARTFR.RXFE: the receive FIFO, or holding register, is empty.
    private static let receiveEmpty: UInt32 = 1 << 4
    /// The receive (RXIM/RXIC, bit 4) and receive timeout (RTIM/RTIC,
    /// bit 6) interrupts. The timeout one fires when the FIFO holds fewer
    /// bytes than its trigger level and no more arrive.
    private static let receiveInterrupts: UInt32 = (1 << 4) | (1 << 6)

    /// Turns on the PL011's receive interrupts, so each byte that arrives
    /// reaches `Console.received(_:)`. Call it once, after
    /// `startInterrupts()` and `Console.prepareInput()`. Bytes that
    /// arrived before are taken now.
    static func startSerialInput() {
        withInterruptsDisabled {
            // UARTCR: UARTEN (bit 0) and RXE (bit 9), which the PL011's
            // manual requires for it to receive. QEMU leaves UARTEN clear
            // and receives anyway; a real PL011 wouldn't.
            let control = mmio_read32(uartAddress + uartControl)
            mmio_write32(uartAddress + uartControl, control | (1 << 0) | (1 << 9))
            let mask = mmio_read32(uartAddress + interruptMask)
            mmio_write32(uartAddress + interruptMask, mask | receiveInterrupts)
            receiveSerialInput()
        }
    }

    /// Clears the PL011's receive interrupts, then hands every byte waiting
    /// in it to the console. Called from `arch_interrupt` for the console's
    /// interrupt. Clearing first matters: a byte that arrives while this
    /// drains raises the interrupt again, where clearing last would wipe
    /// its interrupt and strand it. UARTDR's bits 11:8 are error flags,
    /// which are dropped with the byte's high bits.
    static func receiveSerialInput() {
        mmio_write32(uartAddress + interruptClear, receiveInterrupts)
        while mmio_read32(uartAddress + uartFlags) & receiveEmpty == 0 {
            Console.received(UInt8(truncatingIfNeeded: mmio_read32(uartAddress)))
        }
    }

    /// Maps `range` one to one as normal memory in the boot map's level 1
    /// table, with 1 GiB blocks where a whole GiB fits and 2 MiB level 2
    /// blocks elsewhere, and returns where mapping stopped: `range.end`,
    /// or earlier if the page table pool ran out. `range` is in whole
    /// 2 MiB pages, outside the boot map and below `memoryLimit`.
    /// Anything already mapped is left as it is.
    static func mapRAM(_ range: MemoryRange) -> UInt {
        let gibibyte: UInt = 0x4000_0000
        let level1 = UnsafeMutablePointer<UInt64>(bitPattern: boot_page_table_address())!
        var address = range.start
        defer { arch_page_tables_changed() }
        while address < range.end {
            let index = Int(address / gibibyte)
            let entry = level1[index]
            let nextGibibyte = (address / gibibyte + 1) * gibibyte
            if entry & descriptorType == blockDescriptor {
                address = min(nextGibibyte, range.end)
                continue
            }
            if entry == 0, address % gibibyte == 0, range.end - address >= gibibyte {
                level1[index] = UInt64(address) | normalMemoryBlock
                address += gibibyte
                continue
            }

            let level2Address: UInt
            if entry & descriptorType == tableDescriptor {
                level2Address = UInt(entry & outputAddressMask)
            } else {
                guard let table = pageTablePool.take() else {
                    return address
                }
                level1[index] = UInt64(table) | tableDescriptor
                level2Address = table
            }
            let level2 = UnsafeMutablePointer<UInt64>(bitPattern: level2Address)!
            let level2Index = Int((address / largePageSize) % 512)
            if level2[level2Index] == 0 {
                level2[level2Index] = UInt64(address) | normalMemoryBlock
            }
            address += largePageSize
        }
        return address
    }

    // Descriptors, as in Boot.S (Arm ARM D8.3.1): bits 1:0 are 0b01 for a
    // block and 0b11 for a table at levels 1 and 2. A block of normal
    // memory has AttrIndx 1 (bits 4:2), inner shareable (SH, bits 9:8),
    // the access flag (bit 10), and UXN (bit 54).
    private static let descriptorType: UInt64 = 0b11
    private static let blockDescriptor: UInt64 = 0b01
    private static let tableDescriptor: UInt64 = 0b11
    private static let normalMemoryBlock: UInt64 = blockDescriptor | (1 << 2) | (3 << 8) | (1 << 10) | (1 << 54)
    /// A descriptor's output address, bits 47:12.
    private static let outputAddressMask: UInt64 = 0x0000_FFFF_FFFF_F000

    static func powerOff() -> Never {
        arch_psci_system_off()
        panic("PSCI SYSTEM_OFF returned without powering off.")
    }

    /// Stops QEMU with `status`, for test kernels. Needs QEMU_TEST_FLAGS
    /// from arch.mk, which turn on semihosting.
    static func exitQEMU(status: UInt8) -> Never {
        arch_semihosting_exit(UInt64(status))
        panic("Semihosting exit returned without stopping QEMU.")
    }

    static func halt() -> Never {
        arch_halt()
    }
}
