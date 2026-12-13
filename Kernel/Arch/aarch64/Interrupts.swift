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
    private static let targets: UInt = 0x800                 // GICD_ITARGETSRn
    private static let configuration: UInt = 0xC00           // GICD_ICFGRn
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

    /// The software-generated interrupt that tells a core to stop, which
    /// `Platform.stopOtherCores()` sends.
    static let stopInterruptID: UInt32 = 2

    /// The software-generated interrupt that wakes a resting core to take
    /// a ready thread, which `Platform.wakeCore(_:)` sends.
    static let wakeInterruptID: UInt32 = 3

    /// Each core's bit in GICD_ITARGETSRn and GICD_SGIR's target list, by
    /// core number, which each core records as it starts its CPU
    /// interface.
    nonisolated(unsafe) private static var coreTargets = InlineArray<8, UInt32>(repeating: 0)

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
        startCPUInterface()
    }

    /// Gives this core's software-generated and private peripheral
    /// interrupts, IDs 0 to 31, the same priority, enables the stop
    /// interrupt, and turns this core's CPU interface on. The distributor
    /// keeps their registers for each core (section 4.3), so each core sets
    /// its own: `start()` for the first, and `Platform.startCoreInterrupts()`
    /// for the rest.
    static func startCPUInterface() {
        let priorities = defaultPriority * 0x0101_0101
        for register: UInt in 0..<8 {
            mmio_write32(distributor + priority + register * 4, priorities)
        }
        enable(stopInterruptID)
        enable(wakeInterruptID)
        coreTargets[Cores.current] = ownTarget
        mmio_write32(cpuInterface + priorityMask, openMask)
        mmio_write32(cpuInterface + cpuControl, 1)
    }

    /// This core's bit in GICD_ITARGETSRn. GICD_ITARGETSR0 to 7, for IDs
    /// 0 to 31, read as this core's own bit in every byte (section
    /// 4.3.12); a GIC that serves one core reads them as zero, and its
    /// core's bit is bit 0.
    static var ownTarget: UInt32 {
        let target = mmio_read32(distributor + targets) & 0xFF
        return target == 0 ? 1 : target
    }

    /// Acknowledges the highest-priority pending interrupt and returns
    /// GICC_IAR, whose interrupt ID is in bits 9:0. IDs 1020 to 1023 are
    /// special: 1023 means nothing was pending, a spurious interrupt.
    static func acknowledgeInterrupt() -> UInt32 {
        mmio_read32(cpuInterface + acknowledge)
    }

    /// How many interrupt IDs the GIC has: 32 * (GICD_TYPER.ITLinesNumber
    /// + 1), at most 1020.
    static var lineCount: UInt32 {
        min(32 * ((mmio_read32(distributor + controllerType) & 0x1F) + 1), 1020)
    }

    /// Sends shared peripheral interrupt `interrupt` to this core, with
    /// its trigger, and enables it. Returns false, changing nothing, if
    /// it isn't a shared peripheral interrupt the GIC has.
    static func route(_ interrupt: DeviceInterrupt) -> Bool {
        let id = interrupt.id
        guard id >= 32, id < lineCount else {
            return false
        }
        // GICD_ICFGRn: two bits per interrupt, sixteen to a register; the
        // upper bit of each pair set means edge-triggered (section 4.3.13).
        let configurationRegister = distributor + configuration + UInt(id / 16) * 4
        let edgeBit: UInt32 = 1 << ((id % 16) * 2 + 1)
        let current = mmio_read32(configurationRegister)
        mmio_write32(configurationRegister, interrupt.isEdgeTriggered ? current | edgeBit : current & ~edgeBit)
        // GICD_ITARGETSRn: one byte per interrupt, four to a register, each
        // bit a CPU interface (section 4.3.12). A GIC that serves one core
        // makes these read as zero and ignores writes, sending everything
        // to that core.
        let targetRegister = distributor + targets + UInt(id / 4) * 4
        let shift = (id % 4) * 8
        let targetBits = mmio_read32(targetRegister) & ~(0xFF << shift)
        mmio_write32(targetRegister, targetBits | (ownTarget << shift))
        enable(id)
        return true
    }

    #if KERNEL_TESTS
    /// Whether interrupt `id` is enabled, from GICD_ISENABLERn.
    static func isEnabled(_ id: UInt32) -> Bool {
        mmio_read32(distributor + setEnable + UInt(id / 32) * 4) & (1 << (id % 32)) != 0
    }

    /// The CPU interfaces interrupt `id` goes to, from GICD_ITARGETSRn.
    static func targetsOf(_ id: UInt32) -> UInt32 {
        (mmio_read32(distributor + targets + UInt(id / 4) * 4) >> ((id % 4) * 8)) & 0xFF
    }

    /// Whether interrupt `id` is edge-triggered, from GICD_ICFGRn.
    static func isEdgeTriggered(_ id: UInt32) -> Bool {
        mmio_read32(distributor + configuration + UInt(id / 16) * 4) & (1 << ((id % 16) * 2 + 1)) != 0
    }
    #endif

    /// Lets interrupt `id` through to this core.
    static func enable(_ id: UInt32) {
        mmio_write32(distributor + setEnable + UInt(id / 32) * 4, 1 << (id % 32))
    }

    /// Tells the GIC the interrupt that `acknowledgeInterrupt` returned is
    /// handled, so it can send that one again.
    static func endInterrupt(_ acknowledged: UInt32) {
        mmio_write32(cpuInterface + endOfInterrupt, acknowledged)
    }

    /// Sends software-generated interrupt `id`, 0 to 15, to every core but
    /// this one (GICD_SGIR.TargetListFilter, bits 25:24, of 0b01).
    static func sendToOthers(_ id: UInt32) {
        mmio_write32(distributor + softwareInterrupt, (0b01 << 24) | id)
    }

    /// Sends software-generated interrupt `id`, 0 to 15, to core `core`
    /// (GICD_SGIR.TargetListFilter, bits 25:24, of 0b00, with its bit in
    /// CPUTargetList, bits 23:16).
    static func send(_ id: UInt32, toCore core: Int) {
        mmio_write32(distributor + softwareInterrupt, (coreTargets[core] << 16) | id)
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
    /// Sets up the GIC, routes the console's interrupt to this core, and
    /// unmasks IRQs. Call it once, after `start`. Until
    /// `startSerialInput()` turns the UART's receive interrupts on, it
    /// raises none.
    static func startInterrupts() {
        GIC.start()
        routeDeviceInterrupt(consoleInterrupt)
        arch_enable_interrupts()
    }

    /// Routes `interrupt` to this core, or panics saying why it can't.
    static func routeDeviceInterrupt(_ interrupt: DeviceInterrupt) {
        guard GIC.route(interrupt) else {
            panic("Can't route a device's interrupt.") {
                Console.write("  GIC interrupt ID ")
                Console.write(decimal: UInt(interrupt.id))
                Console.write(" isn't a shared peripheral interrupt this GIC has; it has ")
                Console.write(decimal: UInt(GIC.lineCount))
                Console.write(" IDs\n")
            }
        }
    }

    /// Sets up this core's side of the GIC, for a core after the first,
    /// which `start()` set the distributor up for.
    static func startCoreInterrupts() {
        GIC.startCPUInterface()
    }

    /// Starts core `number` at `secondary_entry` in Boot.S, with PSCI
    /// CPU_ON. Returns false if the firmware refused.
    static func startCore(_ number: Int) -> Bool {
        arch_psci_cpu_on(UInt64(Cores.hardwareID(of: number)), UInt64(secondary_entry_address()), UInt64(number)) == 0
    }

    /// Sends core `number` the wake interrupt, which ends its rest in its
    /// idle thread. Safe holding a lock, and in an interrupt handler.
    static func wakeCore(_ number: Int) {
        GIC.send(GIC.wakeInterruptID, toCore: number)
    }

    /// Sends every other core the stop interrupt, which halts it. A core
    /// with IRQs masked doesn't take it until it unmasks them; one waiting
    /// for a spin lock halts by itself instead.
    static func stopOtherCores() {
        GIC.sendToOthers(GIC.stopInterruptID)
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
        let core = arch_core_number()
        core_count_tick(core)
        if core == 0 {
            Clock.tick()
        }
        Threads.tick()
        GIC.endInterrupt(acknowledged)
        // Last, after the EOI, since switching threads here may not come
        // back until the thread runs again, and until then the GIC would
        // hold back every interrupt of this one's priority or lower.
        Threads.preemptIfDue()
        return
    }
    if id == GIC.stopInterruptID, Cores.isStopping {
        Platform.halt()
    }
    if id == GIC.wakeInterruptID {
        GIC.endInterrupt(acknowledged)
        Threads.preemptIfDue()
        return
    }
    if id == Platform.consoleInterrupt.id {
        Platform.receiveSerialInput()
        GIC.endInterrupt(acknowledged)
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
