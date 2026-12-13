/// The GICv2 interrupt controller on QEMU's virt machine, and the handler
/// Boot.S calls for every IRQ. Register offsets and fields are from the
/// Arm GIC Architecture Specification, version 2 (IHI 0048B), chapter 4.
/// Without the security extensions, as QEMU's virt machine has it, every
/// interrupt is in group 0 and reaches the CPU as an IRQ.
enum GIC {
    /// The distributor's and the CPU interface's registers, from the
    /// device tree. `Platform.start` sets them.
    nonisolated(unsafe) static var distributor: UInt = 0
    nonisolated(unsafe) static var cpuInterface: UInt = 0

    // Distributor registers.
    private static let distributorControl: UInt = 0x000      // GICD_CTLR
    private static let controllerType: UInt = 0x004          // GICD_TYPER
    private static let setEnable: UInt = 0x100               // GICD_ISENABLERn
    private static let clearEnable: UInt = 0x180             // GICD_ICENABLERn
    private static let clearPending: UInt = 0x280            // GICD_ICPENDRn
    private static let priority: UInt = 0x400                // GICD_IPRIORITYRn
    private static let softwareInterrupt: UInt = 0xF00       // GICD_SGIR

    // CPU interface registers.
    private static let cpuControl: UInt = 0x000              // GICC_CTLR
    private static let priorityMask: UInt = 0x004            // GICC_PMR
    private static let acknowledge: UInt = 0x00C             // GICC_IAR
    private static let endOfInterrupt: UInt = 0x010          // GICC_EOIR

    /// The priority every interrupt gets. Lower is more urgent, and an
    /// interrupt reaches the CPU only if its priority is below the mask.
    private static let defaultPriority: UInt32 = 0xA0
    private static let openMask: UInt32 = 0xF0

    /// Disables and clears every interrupt, gives each the same priority,
    /// and turns the distributor and this core's CPU interface on.
    static func start() {
        mmio_write32(distributor + distributorControl, 0)
        // GICD_TYPER.ITLinesNumber, bits 4:0: the GIC has 32 * (N + 1)
        // interrupt IDs.
        let groups = UInt(mmio_read32(distributor + controllerType) & 0x1F) + 1
        for group in 0..<groups {
            mmio_write32(distributor + clearEnable + group * 4, 0xFFFF_FFFF)
            mmio_write32(distributor + clearPending + group * 4, 0xFFFF_FFFF)
        }
        // One priority byte per interrupt, four to a register.
        let priorities = defaultPriority * 0x0101_0101
        for register in 0..<groups * 8 {
            mmio_write32(distributor + priority + register * 4, priorities)
        }
        mmio_write32(distributor + distributorControl, 1)
        mmio_write32(cpuInterface + priorityMask, openMask)
        mmio_write32(cpuInterface + cpuControl, 1)
    }

    /// Acknowledges the highest-priority pending interrupt and returns
    /// GICC_IAR, whose interrupt ID is in bits 9:0. IDs 1020 to 1023 are
    /// special: 1023 means nothing was pending, a spurious interrupt.
    static func acknowledgeInterrupt() -> UInt32 {
        mmio_read32(cpuInterface + acknowledge)
    }

    /// Lets interrupt `id` through to this core.
    static func enable(_ id: UInt32) {
        mmio_write32(distributor + setEnable + UInt(id / 32) * 4, 1 << (id % 32))
    }

    /// Tells the GIC the interrupt that `acknowledgeInterrupt` returned is
    /// handled, so it can send that one again.
    static func endInterrupt(_ acknowledged: UInt32) {
        mmio_write32(cpuInterface + endOfInterrupt, acknowledged)
    }

    #if KERNEL_TESTS
    /// Sends software-generated interrupt `id`, 0 to 15, to this core
    /// alone (GICD_SGIR.TargetListFilter, bits 25:24, of 0b10).
    static func sendToSelf(_ id: UInt32) {
        enable(id)
        mmio_write32(distributor + softwareInterrupt, (0b10 << 24) | id)
    }
    #endif
}

extension Platform {
    /// Sets up the GIC and unmasks IRQs. Call it once, after `start`.
    static func startInterrupts() {
        GIC.start()
        arch_enable_interrupts()
    }

    /// Waits until an interrupt arrives, with `wfi`.
    static func waitForInterrupt() {
        arch_wait_for_interrupt()
    }

    #if KERNEL_TESTS
    /// Sends this core an interrupt that nothing handles, for the
    /// UnexpectedInterrupt suite: software-generated interrupt 0.
    static func interruptSelf() {
        GIC.sendToSelf(0)
    }

    /// The software-generated interrupt `sendTestInterrupt()` sends.
    static let testInterruptID: UInt32 = 1

    /// Sends this core the interrupt `TestInterrupt.handler` handles,
    /// software-generated interrupt 1, standing in for a device's.
    static func sendTestInterrupt() {
        GIC.sendToSelf(testInterruptID)
    }
    #endif
}

/// Called from Boot.S for every IRQ, on the interrupted code's stack, with
/// IRQs masked. Returns to the interrupted code, except for an interrupt
/// nothing expects, which panics. A tick may switch to another thread
/// first, and this returns when the interrupted thread runs again.
@_cdecl("arch_interrupt")
func handleInterrupt() {
    #if KERNEL_TESTS
    // Lose every register the entry code didn't save, so the Timer suite
    // catches one it forgot.
    scramble_caller_saved_registers()
    #endif
    let acknowledged = GIC.acknowledgeInterrupt()
    let id = acknowledged & 0x3FF
    // A spurious interrupt, which the GIC sends when the one it signaled
    // was taken back. It isn't acknowledged, so it takes no EOI.
    guard id < 1020 else {
        return
    }
    if id == GenericTimer.interruptID {
        GenericTimer.handleTick()
        GIC.endInterrupt(acknowledged)
        // Last, after the EOI, since switching threads here may not come
        // back until the thread runs again, and until then the GIC would
        // hold back every interrupt of this one's priority or lower.
        Threads.preemptIfDue()
        return
    }
    #if KERNEL_TESTS
    if id == Platform.testInterruptID, let handler = TestInterrupt.handler {
        handler()
        GIC.endInterrupt(acknowledged)
        return
    }
    #endif
    panic("Unexpected interrupt") {
        Console.write("  interrupt ID ")
        Console.write(decimal: UInt(id))
        Console.write("\n")
    }
}
