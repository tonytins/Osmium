/// The timer ticks, and the interrupts that bring each tick return to the
/// code they interrupted with every register as it was.
enum Suite {
    static let name: StaticString = "Timer"

    static func run(_ run: inout TestRun) {
        run.test("the timer keeps ticking") { context in
            let start = Clock.ticks
            var waits = 0
            // Each wait ends at the next interrupt, and only the timer
            // sends any, so ten ticks take about ten waits.
            while Clock.ticks < start + 10, waits < 1000 {
                Platform.waitForInterrupt()
                waits += 1
            }
            context.expect(Clock.ticks >= start + 10, "ten more ticks")
        }
        run.test("registers survive interrupts") { context in
            let start = Clock.ticks
            var calls = 0
            var survived = true
            // Short counts, repeated until 20 ticks have come, so the
            // suite takes about the same time however fast the machine is.
            while Clock.ticks < start + 20, calls < 100_000, survived {
                survived = registers_survive_interrupts(100_000) == 1
                calls += 1
            }
            context.expect(survived, "every register kept its pattern")
            context.expect(Clock.ticks >= start + 20, "twenty ticks came during the counts")
        }
    }
}
