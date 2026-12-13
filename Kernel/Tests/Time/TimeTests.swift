/// Uptime and sleep, measured against the timer's ticks and against a
/// clock that runs without interrupts: the generic timer's count on
/// aarch64, and the PIT on x86_64.
enum Suite {
    static let name: StaticString = "Time"

    static func run(_ run: inout TestRun) {
        run.test("uptime moves forward a tick at a time") { context in
            let before = Clock.uptime
            Platform.waitForTick()
            let after = Clock.uptime
            context.expect(after >= before + 10, "at least one tick of 10 ms later")
            context.expect(after % 10 == 0, "in steps of 10 ms")
        }
        run.test("the timer ticks 100 times a second") { context in
            // Half a second by a clock that interrupts can't slow or speed
            // up, so a rate off by 10% or more, from a wrong x86_64
            // measurement or aarch64 interval, shows here.
            let before = Clock.ticks
            spinWithoutTicks(milliseconds: 500)
            let ticks = Clock.ticks - before
            context.expect(ticks >= 47 && ticks <= 53, "50 ticks, give or take three")
        }
        run.test("sleep waits at least as long as asked") { context in
            for milliseconds: UInt in [1, 10, 25, 50, 100] {
                let before = Clock.uptime
                Clock.sleep(milliseconds: milliseconds)
                let slept = Clock.uptime - before
                context.expect(slept >= milliseconds, "no shorter than asked")
                // Up to a tick for the time not being whole ticks, one for
                // starting partway through a tick, and one to spare.
                context.expect(slept <= milliseconds + 30, "no more than three ticks longer")
            }
        }
        run.test("sleeping for no time returns at once") { context in
            let before = Clock.ticks
            Clock.sleep(milliseconds: 0)
            context.expect(Clock.ticks - before <= 1, "no wait for a tick")
        }
        run.test("a sleep lasts as long by a clock without interrupts") { context in
            #if arch(arm64)
            let start = arch_timer_count()
            Clock.sleep(milliseconds: 30)
            let slept = (arch_timer_count() - start) * 1000 / arch_timer_frequency()
            context.expect(slept >= 30, "no shorter than asked")
            context.expect(slept <= 60, "no more than three ticks longer")
            #else
            // The PIT counts at most 55 ms at a time, so bound each side
            // with a run of its own.
            PIT.start(counts: PIT.frequency * 30 / 1000)
            Clock.sleep(milliseconds: 30)
            context.expect(PIT.isDone, "no shorter than asked: 30 ms of PIT")
            PIT.start(counts: PIT.frequency * 50 / 1000)
            Clock.sleep(milliseconds: 20)
            context.expect(!PIT.isDone, "no more than three ticks longer: within 50 ms of PIT")
            #endif
        }
    }

    /// Spins for `milliseconds` by a clock that doesn't depend on
    /// interrupts.
    private static func spinWithoutTicks(milliseconds: UInt) {
        #if arch(arm64)
        let end = arch_timer_count() + arch_timer_frequency() * UInt64(milliseconds) / 1000
        while arch_timer_count() < end {}
        #else
        // In 10 ms one-shot runs, since the PIT counts at most 55 ms. The
        // restarts between runs make it a little long.
        for _ in 0..<milliseconds / 10 {
            PIT.start(counts: PIT.frequency / 100)
            while !PIT.isDone {}
        }
        #endif
    }
}
