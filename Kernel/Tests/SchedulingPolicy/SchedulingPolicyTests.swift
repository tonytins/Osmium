/// The round-robin policy on its own, given tables of ready entries, and
/// critical sections.
enum Suite {
    static let name: StaticString = "SchedulingPolicy"

    static func run(_ run: inout TestRun) {
        run.test("round robin takes the next ready entry after the current one") { context in
            let ready: InlineArray<8, Bool> = [false, true, false, true, false, false, true, false]
            let isReady = { (entry: Int) in ready[entry] }
            context.expect(RoundRobin.next(after: 1, capacity: 8, isReady: isReady) == 3, "the next one up")
            context.expect(RoundRobin.next(after: 3, capacity: 8, isReady: isReady) == 6, "skipping entries that aren't ready")
            context.expect(RoundRobin.next(after: 6, capacity: 8, isReady: isReady) == 1, "round the end of the table")
        }
        run.test("round robin comes back to the current entry last") { context in
            let isReady = { (entry: Int) in entry == 2 }
            context.expect(RoundRobin.next(after: 2, capacity: 8, isReady: isReady) == 2, "only itself is ready")
        }
        run.test("round robin finds nothing when nothing is ready") { context in
            context.expect(RoundRobin.next(after: 0, capacity: 8, isReady: { _ in false }) == nil, "nil")
        }
        run.test("round robin gives every thread one tick") { context in
            context.expect(RoundRobin.timeSlice(for: Threads.boot) == 1, "one tick")
            context.expect(Threads.Policy.name.utf8CodeUnitCount > 0, "the policy in use has a name")
        }

        run.test("critical sections turn interrupts off, and back on") { context in
            context.expect(arch_interrupts_enabled(), "on before")
            let inside = withInterruptsDisabled { arch_interrupts_enabled() }
            context.expect(!inside, "off inside")
            context.expect(arch_interrupts_enabled(), "on after")
        }
        run.test("critical sections nest") { context in
            let (inner, outer) = withInterruptsDisabled {
                let inner = withInterruptsDisabled { arch_interrupts_enabled() }
                return (inner, arch_interrupts_enabled())
            }
            context.expect(!inner, "off in the inner one")
            context.expect(!outer, "still off once the inner one ends")
            context.expect(arch_interrupts_enabled(), "on after the outer one")
        }
        run.test("critical sections pass on what they throw") { context in
            var threw = false
            do throws(ThreadError) {
                try withInterruptsDisabled { () throws(ThreadError) in throw .tableFull }
            } catch {
                threw = error == .tableFull
            }
            context.expect(threw, "the error comes out")
            context.expect(arch_interrupts_enabled(), "and interrupts are on again")
        }
    }
}
