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

    /// How long a tick lasts.
    static let millisecondsPerTick: UInt = 1000 / ticksPerSecond

    /// Milliseconds since the timer started, as of the last tick, so it
    /// moves in steps of `millisecondsPerTick`.
    static var uptime: UInt {
        ticks * millisecondsPerTick
    }

    /// Waits at least `milliseconds`, letting the core rest between ticks.
    /// It can't know how far through the current tick it starts, so it
    /// waits one more tick than the time needs, which makes it last up to
    /// one tick longer than asked. A sleep longer than the tick count can
    /// hold waits until the count runs out, which at 100 Hz is billions of
    /// years away.
    static func sleep(milliseconds: UInt) {
        guard milliseconds > 0 else {
            return
        }
        let wholeTicks = milliseconds / millisecondsPerTick
        let ticksNeeded = wholeTicks + (milliseconds % millisecondsPerTick == 0 ? 1 : 2)
        let (target, overflow) = ticks.addingReportingOverflow(ticksNeeded)
        let end = overflow ? UInt.max : target
        // Each wait ends at the next interrupt, which is a tick unless
        // something else interrupted. A tick that lands between the check
        // and the wait only makes this wait for the one after.
        while ticks < end {
            Platform.waitForInterrupt()
        }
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
