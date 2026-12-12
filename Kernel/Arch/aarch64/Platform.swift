/// The aarch64 side of the platform contract in `Kernel/Arch/README.md`,
/// for QEMU's virt machine.
enum Platform {
    static let architecture: StaticString = "aarch64"
    static let machine: StaticString = "QEMU virt"

    /// Checks what Boot.S couldn't report: the kernel assumes EL1 throughout.
    static func checkBootState() {
        guard arch_current_el() == 1 else {
            panic("Osmium must start at EL1. Boot QEMU without virtualization=on or secure=on.")
        }
    }

    /// Writes one byte to the PL011 UART, waiting while its transmit FIFO is
    /// full. QEMU's virt machine maps the UART at 0x0900_0000. Registers are
    /// from the PL011 Technical Reference Manual: UARTDR at offset 0x00, and
    /// UARTFR at 0x18 with TXFF in bit 5.
    static func write(_ byte: UInt8) {
        while mmio_read32(0x0900_0018) & (1 << 5) != 0 {}
        mmio_write32(0x0900_0000, UInt32(byte))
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
