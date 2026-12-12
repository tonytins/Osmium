/// The aarch64 side of the platform contract in `Kernel/Arch/README.md`,
/// for QEMU's virt machine.
enum Platform {
    static let architecture: StaticString = "aarch64"
    static let machine: StaticString = "QEMU virt"

    /// The PL011 UART the console writes to. Until `start` reads the
    /// device tree, it's where QEMU's virt machine puts the UART, so a
    /// panic before then can still be reported.
    nonisolated(unsafe) private static var uartAddress: UInt = 0x0900_0000

    /// The RAM Boot.S's boot map covers: the first 1 GiB of RAM on QEMU's
    /// virt machine. The map is an identity map, so these are also the
    /// virtual addresses.
    static let mappedMemory: Range<UInt> = 0x4000_0000..<0x8000_0000

    /// The device memory the boot map covers: everything below RAM, where
    /// QEMU's virt machine puts its devices.
    static let deviceMemory: Range<UInt> = 0..<0x4000_0000

    /// Checks the kernel runs at EL1, which it assumes throughout, then
    /// reads the memory, what's reserved, and the console's UART from the
    /// device tree whose address QEMU passed in x0. The tree must be in the
    /// RAM the boot map covers, and the UART in its device memory.
    static func start(bootArgument: UInt) -> BootMemory {
        guard arch_current_el() == 1 else {
            panic("Osmium must start at EL1. Boot QEMU without virtualization=on or secure=on.")
        }
        let machine = describeMachine(
            deviceTreeAt: bootArgument,
            MachineRequirements(console: "arm,pl011", readable: mappedMemory, devices: deviceMemory),
        )
        uartAddress = machine.consoleAddress
        return machine.memory
    }

    /// Writes one byte to the PL011 UART, waiting while its transmit FIFO is
    /// full. Registers are from the PL011 Technical Reference Manual:
    /// UARTDR at offset 0x00, and UARTFR at 0x18 with TXFF in bit 5.
    static func write(_ byte: UInt8) {
        while mmio_read32(uartAddress + 0x18) & (1 << 5) != 0 {}
        mmio_write32(uartAddress, UInt32(byte))
    }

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
