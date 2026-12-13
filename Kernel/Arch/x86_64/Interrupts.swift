/// The I/O APIC, which takes the PC's device interrupt lines and sends each
/// to a local APIC as a vector. Registers are from Intel's 82093AA I/O
/// APIC datasheet: an index register (IOREGSEL, offset 0x00) picks one of
/// its registers, which a window (IOWIN, offset 0x10) reads and writes.
enum IOAPIC {
    /// Where q35, like most PCs, puts the I/O APIC. Other machines say in
    /// ACPI's MADT, which the kernel reads only for its cores so far.
    static let base: UInt = 0xFEC0_0000

    private static let select: UInt = 0x00                   // IOREGSEL
    private static let window: UInt = 0x10                   // IOWIN
    private static let versionRegister: UInt32 = 0x01        // IOAPICVER
    /// The redirection table, two registers per line from 0x10.
    private static let redirectionTable: UInt32 = 0x10

    /// The ISA interrupt lines a PC wires to the I/O APIC's first 16
    /// inputs. ACPI's MADT can override one; QEMU overrides only the
    /// timer's, line 0.
    static let com1Line: UInt32 = 4

    /// IOAPICVER's version, bits 7:0: 0x11 for the 82093AA, up to 0x20 in
    /// later chipsets and QEMU. Anything else isn't an I/O APIC; a missing
    /// one reads 0xFF or 0.
    static var version: UInt32 {
        read(versionRegister) & 0xFF
    }

    /// How many lines it has: IOAPICVER's maximum redirection entry, bits
    /// 23:16, plus one.
    static var lineCount: UInt32 {
        (read(versionRegister) >> 16 & 0xFF) + 1
    }

    /// Whether an I/O APIC answers at `base`, with a version register that
    /// makes sense and at least the 16 ISA lines.
    static var isPresent: Bool {
        (0x10...0x20).contains(version) && lineCount >= 16
    }

    /// Sends line `line` to `vector` on the local APIC whose ID is
    /// `destination`, as a fixed, edge-triggered, active-high interrupt,
    /// which ISA lines are, and unmasks it. Returns false, changing
    /// nothing, if the I/O APIC has no such line.
    static func route(_ line: UInt32, to vector: UInt32, destination: UInt32) -> Bool {
        guard line < lineCount else {
            return false
        }
        // The low word: vector in bits 7:0, and zeros for fixed delivery,
        // a physical destination, active high, edge-triggered, and
        // unmasked (bit 16). The high word's bits 31:24 (63:56 of the
        // entry) are the destination's APIC ID. Masked while the high word
        // changes, so it never fires half set.
        let entry = redirectionTable + line * 2
        write(entry, 1 << 16)
        write(entry + 1, destination << 24)
        write(entry, vector & 0xFF)
        return true
    }

    #if KERNEL_TESTS
    /// Line `line`'s redirection entry, low word then high.
    static func entry(_ line: UInt32) -> (low: UInt32, high: UInt32) {
        (read(redirectionTable + line * 2), read(redirectionTable + line * 2 + 1))
    }
    #endif

    private static func read(_ register: UInt32) -> UInt32 {
        mmio_write32(base + select, register)
        return mmio_read32(base + window)
    }

    private static func write(_ register: UInt32, _ value: UInt32) {
        mmio_write32(base + select, register)
        mmio_write32(base + window, value)
    }
}

/// The local APIC and legacy PIC setup, and the handler Boot.S calls for
/// every interrupt vector from 32 to 255. Local APIC registers are from
/// the Intel SDM Vol. 3A, chapter 11.
extension Platform {
    /// The vector the local APIC sends for a spurious interrupt. The SDM
    /// suggests one whose low four bits are all set (section 11.9).
    static let spuriousVector: UInt = 0xFF

    // Local APIC register offsets.
    private static let localAPICID: UInt = 0x020             // ID, bits 31:24
    private static let taskPriority: UInt = 0x080            // TPR
    private static let endOfInterrupt: UInt = 0x0B0          // EOI
    private static let spuriousInterrupt: UInt = 0x0F0       // SVR
    private static let interruptCommand: UInt = 0x300        // ICR, low half
    private static let interruptCommandHigh: UInt = 0x310    // ICR, high half
    private static let localInterrupt0: UInt = 0x350         // LVT LINT0

    /// The vector COM1's interrupt arrives on, above the timer's, and
    /// clear of the legacy PICs' 32 to 47.
    static let com1Vector: UInt = 80

    /// The vector that wakes a resting core to take a ready thread, which
    /// `wakeCore(_:)` sends.
    static let wakeVector: UInt = 0xF0

    /// This core's local APIC ID, which the I/O APIC sends interrupts to.
    static var localAPICIdentifier: UInt32 {
        mmio_read32(localAPIC + localAPICID) >> 24
    }

    /// Masks the legacy PIC and the local APIC's LINT0 pin, which carries
    /// the PIC's interrupts, turns the local APIC on, routes COM1's line
    /// through the I/O APIC, and enables interrupts. Call it once, after
    /// `start`. Until `startSerialInput()` turns COM1's receive interrupt
    /// on, it raises none.
    static func startInterrupts() {
        maskLegacyPIC()
        startLocalAPIC()
        routeDeviceInterrupt(line: IOAPIC.com1Line, to: com1Vector)
        arch_enable_interrupts()
    }

    /// Turns this core's local APIC on, for a core after the first. Each
    /// core has its own, at the same address.
    static func startCoreInterrupts() {
        startLocalAPIC()
    }

    private static func startLocalAPIC() {
        // LVT mask, bit 16.
        mmio_write32(localAPIC + localInterrupt0, 1 << 16)
        // Accept interrupts of every priority.
        mmio_write32(localAPIC + taskPriority, 0)
        // SVR bit 8 turns the APIC on; bits 7:0 are the spurious vector.
        mmio_write32(localAPIC + spuriousInterrupt, (1 << 8) | UInt32(spuriousVector))
    }

    // ICR fields (section 11.6.1): the vector in bits 7:0, the delivery
    // mode in bits 10:8, delivery status in bit 12, the level in bit 14,
    // and the destination shorthand in bits 19:18. The high half's bits
    // 31:24 are the destination's APIC ID.
    private static let initDelivery: UInt32 = 0b101 << 8
    private static let startupDelivery: UInt32 = 0b110 << 8
    private static let nonMaskableDelivery: UInt32 = 0b100 << 8
    private static let deliveryPending: UInt32 = 1 << 12
    private static let assert: UInt32 = 1 << 14

    /// Starts core `number` at `ap_trampoline` in Boot.S, with the INIT,
    /// then two startup IPIs, that the SDM's MP initialization protocol
    /// sends (section 9.4.4.1): 10 ms after INIT, then again 200 µs after
    /// the first, for which a millisecond's sleep, at least a tick, stands
    /// in. The calling thread sleeps meanwhile. Returns false for a core
    /// whose APIC ID is past the 8 bits the ICR holds.
    static func startCore(_ number: Int) -> Bool {
        let id = Cores.hardwareID(of: number)
        guard id <= 0xFF else {
            return false
        }
        let trampoline = UnsafeMutableRawPointer(bitPattern: UInt(AP_TRAMPOLINE_ADDRESS))!
        trampoline.copyMemory(from: UnsafeRawPointer(bitPattern: ap_trampoline_address())!, byteCount: ap_trampoline_size())

        // The startup IPI's vector is the page the core starts in.
        let startPage = UInt32(AP_TRAMPOLINE_ADDRESS >> 12)
        sendInterruptCommand(initDelivery | assert, to: UInt32(id))
        Clock.sleep(milliseconds: 10)
        sendInterruptCommand(startupDelivery | assert | startPage, to: UInt32(id))
        Clock.sleep(milliseconds: 1)
        sendInterruptCommand(startupDelivery | assert | startPage, to: UInt32(id))
        return true
    }

    /// Sends core `number` the wake interrupt, which ends its rest in its
    /// idle thread, as a fixed interrupt to its APIC ID. Safe holding a
    /// lock, and in an interrupt handler.
    static func wakeCore(_ number: Int) {
        sendInterruptCommand(assert | UInt32(wakeVector), to: UInt32(Cores.hardwareID(of: number)))
    }

    /// Sends every other running core a non-maskable interrupt, which
    /// halts it once `Cores.isStopping` is set, even one waiting with
    /// interrupts disabled. Each is sent to its own APIC ID rather than
    /// to all but this core, which would reach cores the kernel never
    /// started too, and QEMU resets the machine when one of those takes it.
    static func stopOtherCores() {
        let current = Cores.current
        for number in 0..<Cores.count where number != current && Cores.isRunning(number) {
            sendInterruptCommand(nonMaskableDelivery | assert, to: UInt32(Cores.hardwareID(of: number)))
        }
    }

    /// Writes the ICR, high half first, since writing the low half sends
    /// it, then waits for the local APIC to accept it.
    private static func sendInterruptCommand(_ command: UInt32, to destination: UInt32) {
        mmio_write32(localAPIC + interruptCommandHigh, destination << 24)
        mmio_write32(localAPIC + interruptCommand, command)
        while mmio_read32(localAPIC + interruptCommand) & deliveryPending != 0 {
            arch_spin_hint()
        }
    }


    /// Routes I/O APIC line `line` to `vector` on this core, or panics
    /// saying why it can't.
    static func routeDeviceInterrupt(line: UInt32, to vector: UInt) {
        guard IOAPIC.isPresent else {
            panic("Can't route a device's interrupt.") {
                Console.write("  no I/O APIC at ")
                Console.write(hex: IOAPIC.base)
                Console.write(": its version register reads ")
                Console.write(hex: UInt(IOAPIC.version))
                Console.write("\n")
            }
        }
        guard IOAPIC.route(line, to: UInt32(vector), destination: localAPICIdentifier) else {
            panic("Can't route a device's interrupt.") {
                Console.write("  I/O APIC line ")
                Console.write(decimal: UInt(line))
                Console.write(" isn't one of its ")
                Console.write(decimal: UInt(IOAPIC.lineCount))
                Console.write(" lines\n")
            }
        }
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
        let core = arch_core_number()
        core_count_tick(core)
        if core == 0 {
            Clock.tick()
        }
        Threads.tick()
        Platform.endInterrupt()
        // Last, after the EOI, since switching threads here may not come
        // back until the thread runs again, and until then the local APIC
        // would hold back every interrupt below this one's priority.
        Threads.preemptIfDue()
        return
    }
    if vector == Platform.wakeVector {
        Platform.endInterrupt()
        Threads.preemptIfDue()
        return
    }
    if vector == Platform.com1Vector {
        Platform.receiveSerialInput()
        Platform.endInterrupt()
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
