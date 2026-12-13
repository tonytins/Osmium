import Synchronization

/// Counts the timer's ticks, which `Platform.startTimer(ticksPerSecond:)`
/// starts and each architecture's interrupt handler reports.
enum Clock {
    /// How often the timer ticks.
    static let ticksPerSecond: UInt = 100

    /// An atomic, so a loop waiting for a tick reads it again each time
    /// rather than once. Only the interrupt handler writes it, with
    /// interrupts masked, so a relaxed increment is enough.
    private static let tickCount = Atomic<UInt>(0)

    /// Ticks since the timer started.
    static var ticks: UInt {
        tickCount.load(ordering: .relaxed)
    }

    /// Counts one tick. Only the timer's interrupt handler calls it.
    static func tick() {
        tickCount.wrappingAdd(1, ordering: .relaxed)
    }
}

/// Stops the kernel when a tick that should have come didn't, which would
/// otherwise leave anything waiting for one waiting forever.
/// `Platform.waitForTick()` calls it.
func timerIsntTicking() -> Never {
    panic("The timer isn't ticking.") {
        Console.write("  no tick arrived in the time several should have\n")
    }
}
