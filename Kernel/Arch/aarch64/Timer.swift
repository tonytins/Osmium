/// The generic timer's EL1 virtual timer (Arm ARM D11.2), which raises
/// PPI 11, GIC interrupt ID 27, when its count reaches its compare value.
/// Each tick moves the compare value on by one interval, rather than
/// counting from when the handler ran, so handling time doesn't add up.
/// Each core has its own timer, and the count they compare is the same on
/// every core.
enum GenericTimer {
    /// The virtual timer's PPI, 11, plus 16, where PPIs start: the ID the
    /// Server Base System Architecture gives it, and QEMU's virt machine
    /// uses.
    static let interruptID: UInt32 = 27

    /// Timer counts per tick, which the first core works out and the rest
    /// use.
    nonisolated(unsafe) private(set) static var interval: UInt64 = 0

    /// CNTV_CTL_EL0.ENABLE, bit 0, with IMASK, bit 1, clear.
    private static let enabled: UInt64 = 1

    static func start(ticksPerSecond: UInt) {
        let frequency = arch_timer_frequency()
        guard frequency >= UInt64(ticksPerSecond) else {
            panic("The generic timer's frequency is too low to tick with.") {
                Console.write("  CNTFRQ_EL0 ")
                Console.write(decimal: UInt(frequency))
                Console.write(" Hz\n")
            }
        }
        interval = frequency / UInt64(ticksPerSecond)
        startThisCore()
    }

    /// Starts this core's timer at `interval`, which `start` set.
    static func startThisCore() {
        arch_timer_set_deadline(arch_timer_count() + interval)
        arch_timer_set_control(enabled)
        GIC.enable(interruptID)
    }

    /// Sets this core's next deadline, one interval after the last. If
    /// ticks were missed, the new deadline has already passed, so the
    /// timer fires again at once until the count catches up.
    static func handleTick() {
        arch_timer_set_deadline(arch_timer_deadline() + interval)
    }
}

extension Platform {
    /// Starts the generic timer ticking `ticksPerSecond` times a second,
    /// and waits for the first tick. Panics if the timer can't tick at
    /// that rate, or if the first tick doesn't come. Call it once, after
    /// `startInterrupts`.
    static func startTimer(ticksPerSecond: UInt) {
        GenericTimer.start(ticksPerSecond: ticksPerSecond)
        waitForTick()
    }

    /// Starts this core's timer at the first core's rate, for a core after
    /// the first. Its ticks count in `Cores.ticks(of:)`, not `Clock`.
    static func startCoreTimer() {
        GenericTimer.startThisCore()
    }

    /// Waits for the next tick, and panics if none comes within ten
    /// ticks' time by the timer's own count, which runs whether or not
    /// it interrupts.
    static func waitForTick() {
        let start = Clock.ticks
        let limit = arch_timer_count() + 10 * GenericTimer.interval
        while Clock.ticks == start {
            if arch_timer_count() > limit {
                timerIsntTicking()
            }
        }
    }

    #if KERNEL_TESTS
    /// Stops the timer interrupting, for the StoppedTimer suite.
    static func stopTimer() {
        arch_timer_set_control(0)
    }
    #endif
}
