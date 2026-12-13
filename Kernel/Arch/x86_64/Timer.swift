/// The local APIC's timer (Intel SDM Vol. 3A, section 11.5.4), which
/// counts down from an initial count at a rate the SDM doesn't give, so
/// it's measured against the PIT, whose rate is fixed, before it starts.
enum APICTimer {
    /// The timer's interrupt vector, above the legacy PICs' 32 to 47.
    static let vector: UInt = 48

    // Local APIC register offsets.
    static let timerVector: UInt = 0x320                     // LVT timer
    private static let initialCount: UInt = 0x380
    private static let currentCount: UInt = 0x390
    private static let divideConfiguration: UInt = 0x3E0

    /// LVT bits: mask (16) and periodic mode (17, with bit 18 clear).
    static let masked: UInt32 = 1 << 16
    private static let periodic: UInt32 = 1 << 17

    /// Timer counts per tick, which the first core measures and the rest
    /// use.
    nonisolated(unsafe) private static var countsPerTick: UInt32 = 0

    /// The PIT counts for 50 ms while the APIC timer is measured: about
    /// as long as its 16-bit counter allows, for the most precise result.
    private static let measurementsPerSecond: UInt = 20

    static func start(ticksPerSecond: UInt) {
        let apic = Platform.localAPIC
        // Divide the timer's input by 16 (divide configuration 0b0011),
        // so a second takes fewer counts than its 32-bit counter holds.
        mmio_write32(apic + divideConfiguration, 0b0011)
        mmio_write32(apic + timerVector, masked)

        PIT.start(counts: PIT.frequency / measurementsPerSecond)
        mmio_write32(apic + initialCount, UInt32.max)
        while !PIT.isDone {
            guard mmio_read32(apic + currentCount) != 0 else {
                panic("The PIT didn't finish counting.")
            }
        }
        let elapsed = UInt(UInt32.max - mmio_read32(apic + currentCount))
        let countsPerTick = elapsed * measurementsPerSecond / ticksPerSecond
        guard countsPerTick > 0, countsPerTick <= UInt(UInt32.max) else {
            panic("The local APIC timer's rate can't tick as often as asked.") {
                Console.write("  ")
                Console.write(decimal: elapsed)
                Console.write(" counts in 50 ms\n")
            }
        }

        self.countsPerTick = UInt32(countsPerTick)
        startThisCore()
    }

    /// Starts this core's timer at `countsPerTick`, which `start` measured.
    static func startThisCore() {
        let apic = Platform.localAPIC
        mmio_write32(apic + divideConfiguration, 0b0011)
        mmio_write32(apic + timerVector, periodic | UInt32(vector))
        mmio_write32(apic + initialCount, countsPerTick)
    }
}

/// Channel 2 of the 8254 programmable interval timer, the only channel
/// whose output software can read, through port 0x61 (the PC's system
/// control port B: bit 0 gates channel 2, bit 1 sends it to the speaker,
/// and bit 5 reads its output).
enum PIT {
    /// The PIT's input clock: 1.193182 MHz.
    static let frequency: UInt = 1_193_182

    /// Counts `counts` (at most 65535) once, in mode 0, which raises the
    /// output when the count reaches zero.
    static func start(counts: UInt) {
        let control = port_read8(0x61)
        port_write8(0x61, (control & ~0b10) | 0b01)
        // Command port 0x43: channel 2 (bits 7:6 = 0b10), low byte then
        // high byte (bits 5:4 = 0b11), mode 0 (bits 3:1), binary.
        port_write8(0x43, 0b1011_0000)
        port_write8(0x42, UInt8(counts & 0xFF))
        port_write8(0x42, UInt8((counts >> 8) & 0xFF))
    }

    /// Whether the count `start` set has reached zero.
    static var isDone: Bool {
        port_read8(0x61) & (1 << 5) != 0
    }
}

extension Platform {
    /// Measures the local APIC timer, starts it ticking `ticksPerSecond`
    /// times a second, and waits for the first tick. Panics if the timer
    /// can't be measured or tick at that rate, or if the first tick
    /// doesn't come. Call it once, after `startInterrupts`.
    static func startTimer(ticksPerSecond: UInt) {
        APICTimer.start(ticksPerSecond: ticksPerSecond)
        waitForTick()
    }

    /// Starts this core's timer at the first core's rate, for a core after
    /// the first. Its ticks count in `Cores.ticks(of:)`, not `Clock`.
    static func startCoreTimer() {
        APICTimer.startThisCore()
    }

    /// Waits for the next tick, and panics if none comes within the 50 ms
    /// the PIT counts, five ticks' time at 100 Hz.
    static func waitForTick() {
        let start = Clock.ticks
        PIT.start(counts: PIT.frequency / 20)
        while Clock.ticks == start {
            if PIT.isDone {
                timerIsntTicking()
            }
        }
    }

    #if KERNEL_TESTS
    /// Stops the timer interrupting, for the StoppedTimer suite.
    static func stopTimer() {
        mmio_write32(localAPIC + APICTimer.timerVector, APICTimer.masked)
    }
    #endif
}
