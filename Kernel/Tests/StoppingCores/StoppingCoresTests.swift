/// Stopping the other cores, as a panic does first, stops them for good:
/// their timers' ticks stop being counted. arch.mk boots QEMU with -smp 4.
enum Suite {
    static let name: StaticString = "StoppingCores"

    static func run(_ run: inout TestRun) {
        run.test("the other cores stop") { context in
            context.expect(Cores.runningCount == 4, "four running")
            context.expect(!Cores.isStopping, "nothing stopping yet")
            Cores.stopOthers()
            context.expect(Cores.isStopping, "stopping")
            // Each takes the stop as soon as it can, at most a tick away.
            Clock.sleep(milliseconds: 50)
            var stopped = InlineArray<8, UInt>(repeating: 0)
            for number in 1..<Cores.count {
                stopped[number] = Cores.ticks(of: number)
            }
            let first = Cores.ticks(of: 0)
            Clock.sleep(milliseconds: 100)
            context.expect(Cores.ticks(of: 0) > first, "this core still ticks")
            for number in 1..<Cores.count {
                context.expect(Cores.ticks(of: number) == stopped[number], "the others don't")
            }
        }
    }
}
