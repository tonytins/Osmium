/// The local APIC and legacy PIC setup, and the handler Boot.S calls for
/// every interrupt vector from 32 to 255. Local APIC registers are from
/// the Intel SDM Vol. 3A, chapter 11.
extension Platform {
    /// The vector the local APIC sends for a spurious interrupt. The SDM
    /// suggests one whose low four bits are all set (section 11.9).
    static let spuriousVector: UInt = 0xFF

    // Local APIC register offsets.
    private static let taskPriority: UInt = 0x080            // TPR
    private static let endOfInterrupt: UInt = 0x0B0          // EOI
    private static let spuriousInterrupt: UInt = 0x0F0       // SVR
    private static let interruptCommand: UInt = 0x300        // ICR, low half
    private static let localInterrupt0: UInt = 0x350         // LVT LINT0

    /// Masks the legacy PIC and the local APIC's LINT0 pin, which carries
    /// the PIC's interrupts, turns the local APIC on, and enables
    /// interrupts. Call it once, after `start`.
    static func startInterrupts() {
        maskLegacyPIC()
        // LVT mask, bit 16.
        mmio_write32(localAPIC + localInterrupt0, 1 << 16)
        // Accept interrupts of every priority.
        mmio_write32(localAPIC + taskPriority, 0)
        // SVR bit 8 turns the APIC on; bits 7:0 are the spurious vector.
        mmio_write32(localAPIC + spuriousInterrupt, (1 << 8) | UInt32(spuriousVector))
        arch_enable_interrupts()
    }

    /// Tells the local APIC the interrupt in service is handled, by
    /// writing 0 to its EOI register.
    static func endInterrupt() {
        mmio_write32(localAPIC + endOfInterrupt, 0)
    }

    /// Waits until an interrupt arrives, with `hlt`.
    static func waitForInterrupt() {
        arch_wait_for_interrupt()
    }

    /// Moves the two 8259 PICs' interrupts to vectors 32 to 47, away from
    /// the CPU exceptions that SeaBIOS's setup would overlap, and masks all
    /// sixteen. The initialization words are from the 8259A datasheet:
    /// ICW1 0x11 starts initialization and asks for ICW4, ICW2 is the
    /// first vector, ICW3 wires the second PIC to the first's line 2, and
    /// ICW4 0x01 is 8086 mode. A write to port 0x80 between steps gives a
    /// real PIC time to settle.
    private static func maskLegacyPIC() {
        writePIC(0x20, 0x11)
        writePIC(0xA0, 0x11)
        writePIC(0x21, 32)
        writePIC(0xA1, 40)
        writePIC(0x21, 1 << 2)
        writePIC(0xA1, 2)
        writePIC(0x21, 0x01)
        writePIC(0xA1, 0x01)
        writePIC(0x21, 0xFF)
        writePIC(0xA1, 0xFF)
    }

    private static func writePIC(_ port: UInt16, _ value: UInt8) {
        port_write8(port, value)
        port_write8(0x80, 0)
    }

    #if KERNEL_TESTS
    /// Sends this core an interrupt that nothing handles, for the
    /// UnexpectedInterrupt suite: vector 64, through the ICR with the
    /// "self" destination shorthand (bits 19:18 of 0b01) and fixed
    /// delivery.
    static func interruptSelf() {
        mmio_write32(localAPIC + interruptCommand, (0b01 << 18) | 64)
    }

    /// The vector `sendTestInterrupt()` sends.
    static let testInterruptVector: UInt = 65

    /// Sends this core the interrupt `TestInterrupt.handler` handles,
    /// vector 65, through the ICR as `interruptSelf()` does, standing in
    /// for a device's.
    static func sendTestInterrupt() {
        mmio_write32(localAPIC + interruptCommand, (0b01 << 18) | UInt32(testInterruptVector))
    }
    #endif
}

/// Called from Boot.S for every interrupt, on the interrupted code's stack,
/// with interrupts masked. Returns to the interrupted code, except for an
/// interrupt nothing expects, which panics. A tick may switch to another
/// thread first, and this returns when the interrupted thread runs again.
@_cdecl("arch_interrupt")
func handleInterrupt(vector: UInt) {
    #if KERNEL_TESTS
    // Lose every register the entry code didn't save, so the Timer suite
    // catches one it forgot.
    scramble_caller_saved_registers()
    #endif
    // A spurious interrupt isn't in service, so it takes no EOI
    // (section 11.9).
    guard vector != Platform.spuriousVector else {
        return
    }
    if vector == APICTimer.vector {
        Clock.tick()
        Platform.endInterrupt()
        // Last, after the EOI, since switching threads here may not come
        // back until the thread runs again, and until then the local APIC
        // would hold back every interrupt below this one's priority.
        Threads.preemptIfDue()
        return
    }
    #if KERNEL_TESTS
    if vector == Platform.testInterruptVector, let handler = TestInterrupt.handler {
        handler()
        Platform.endInterrupt()
        return
    }
    #endif
    panic("Unexpected interrupt") {
        Console.write("  vector ")
        Console.write(decimal: vector)
        Console.write("\n")
    }
}
