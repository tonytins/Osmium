/// Guards what this suite's threads share, which may run on other cores
/// at the same time.
private let shared = SpinLock()

/// Threads that block, in `Clock.sleep` and `Threads.join(_:)`, let other
/// threads run, or the core rest, until what they wait for happens. The
/// timer runs, so threads can be preempted: they change shared variables
/// only holding a lock, and the tests wait for a state rather than
/// expect it after one switch.
enum Suite {
    static let name: StaticString = "Blocking"

    static func run(_ run: inout TestRun) {
        run.test("sleeping rests the core in the idle thread") { context in
            let idleBefore = Threads.ticksRun(of: Threads.idle) ?? 0
            let bootBefore = Threads.ticksRun(of: Threads.boot) ?? 0
            Clock.sleep(milliseconds: 100)
            let idle = (Threads.ticksRun(of: Threads.idle) ?? 0) - idleBefore
            let boot = (Threads.ticksRun(of: Threads.boot) ?? 0) - bootBefore
            context.expect(idle >= 9, "the idle thread had nearly every tick")
            context.expect(boot <= 1, "the sleeping thread had almost none")
        }

        run.test("sleeping threads wake in order of their times") { context in
            var woke: [Int] = []
            var threads: [ThreadID] = []
            for milliseconds in [60, 20, 40] {
                guard let thread = try? Threads.start(name: "sleeper", {
                    Clock.sleep(milliseconds: UInt(milliseconds))
                    shared.withLock { woke.append(milliseconds) }
                    return 0
                }) else {
                    context.expect(false, "every sleeper starts")
                    return
                }
                threads.append(thread)
            }
            for thread in threads {
                _ = try? Threads.join(thread)
            }
            context.expect(woke == [20, 40, 60], "shortest first")
        }

        run.test("a sleeping thread doesn't hold up the others") { context in
            var sleeperDone = false
            var turns = 0
            guard let sleeper = try? Threads.start(name: "sleeper", {
                Clock.sleep(milliseconds: 50)
                sleeperDone = true
                return 0
            }) else {
                context.expect(false, "the sleeper starts")
                return
            }
            while !sleeperDone {
                turns += 1
                Threads.yield()
            }
            _ = try? Threads.join(sleeper)
            context.expect(turns > 100, "the boot thread kept running while it slept")
        }

        run.test("join blocks until the thread ends") { context in
            guard let thread = try? Threads.start(name: "sleeper", {
                Clock.sleep(milliseconds: 50)
                return 5
            }) else {
                context.expect(false, "the thread starts")
                return
            }
            let bootBefore = Threads.ticksRun(of: Threads.boot) ?? 0
            let before = Clock.ticks
            let end = try? Threads.join(thread)
            let waited = Clock.ticks - before
            let boot = (Threads.ticksRun(of: Threads.boot) ?? 0) - bootBefore
            context.expect(end == .returned(status: 5), "its status")
            context.expect(waited >= 5, "it waited for the sleep")
            context.expect(boot <= 1, "while blocked, not spinning")
        }

        run.test("a thread that ends wakes everything joining it") { context in
            var results: [ThreadError?] = []
            var statuses: [Int] = []
            guard let target = try? Threads.start(name: "target", {
                Clock.sleep(milliseconds: 30)
                return 9
            }) else {
                context.expect(false, "the target starts")
                return
            }
            var joiners: [ThreadID] = []
            for _ in 0..<2 {
                guard let joiner = try? Threads.start(name: "joiner", {
                    do throws(ThreadError) {
                        let end = try Threads.join(target)
                        shared.withLock {
                            if case .returned(let status) = end {
                                statuses.append(status)
                            }
                            results.append(nil)
                        }
                    } catch {
                        shared.withLock { results.append(error) }
                    }
                    return 0
                }) else {
                    context.expect(false, "every joiner starts")
                    return
                }
                joiners.append(joiner)
            }
            for joiner in joiners {
                _ = try? Threads.join(joiner)
            }
            context.expect(statuses == [9], "one joiner gets the status")
            context.expect(results.count == 2, "both woke")
            context.expect(results.contains(.noSuchThread), "the other finds it gone")
        }

        run.test("detaching a thread wakes what's joining it") { context in
            var result: ThreadError?
            guard let target = try? Threads.start(name: "target", {
                Clock.sleep(milliseconds: 30)
                return 0
            }) else {
                context.expect(false, "the target starts")
                return
            }
            guard let joiner = try? Threads.start(name: "joiner", {
                do throws(ThreadError) {
                    _ = try Threads.join(target)
                } catch {
                    result = error
                }
                return 0
            }) else {
                context.expect(false, "the joiner starts")
                return
            }
            while Threads.state(of: joiner) != .blocked(.ending(target)) {
                Threads.yield()
            }
            context.expect((try? Threads.detach(target)) != nil, "it detaches")
            _ = try? Threads.join(joiner)
            context.expect(result == .notJoinable, "the joiner is told it can't join")
            while Threads.state(of: target) != nil {
                Clock.sleep(milliseconds: 10)
            }
        }

        run.test("ticks are counted against the thread that was running") { context in
            var counted: UInt = 0
            guard let thread = try? Threads.start(name: "busy", {
                // Runs without yielding for five ticks.
                let start = Clock.ticks
                while Clock.ticks - start < 5 {}
                counted = Threads.ticksRun(of: Threads.current) ?? 0
                return 0
            }) else {
                context.expect(false, "the thread starts")
                return
            }
            _ = try? Threads.join(thread)
            context.expect(counted >= 4 && counted <= 6, "about five ticks")
        }
    }
}
