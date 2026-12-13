import Synchronization

/// Guards what this suite's threads share, which may run on other cores
/// at the same time.
private let shared = SpinLock()

/// `Threads.end(_:)` ends another thread at once, wherever it is: busy,
/// asleep, joining, or waiting on a queue. It wakes what's joining it, and
/// refuses the threads that never end and the one calling.
enum Suite {
    static let name: StaticString = "Ending"

    /// Read in loops that never yield, so they must be atomics.
    private static let spins = Atomic<UInt>(0)
    private static let woke = Atomic<Bool>(false)

    /// Notes when it's released, to show a closure that held it was.
    private final class Tracker {
        nonisolated(unsafe) static var released = false
        deinit {
            Tracker.released = true
        }
    }

    static func run(_ run: inout TestRun) {
        run.test("a busy thread ends and never runs again") { context in
            spins.store(0, ordering: .relaxed)
            guard let spinner = try? Threads.start(name: "spinner", {
                while true {
                    spins.wrappingAdd(1, ordering: .relaxed)
                }
            }) else {
                context.expect(false, "the spinner starts")
                return
            }
            while spins.load(ordering: .relaxed) == 0 {
                Threads.yield()
            }
            context.expect((try? Threads.end(spinner)) != nil, "it ends")
            context.expect(Threads.state(of: spinner) == .finished, "it's finished")
            let after = spins.load(ordering: .relaxed)
            Clock.sleep(milliseconds: 50)
            context.expect(spins.load(ordering: .relaxed) == after, "it didn't run again")
            context.expect((try? Threads.join(spinner)) == .ended, "joining it says it was ended")
        }

        run.test("a sleeping thread ends and its wake time passes unnoticed") { context in
            woke.store(false, ordering: .relaxed)
            guard let sleeper = try? Threads.start(name: "sleeper", {
                Clock.sleep(milliseconds: 30)
                woke.store(true, ordering: .relaxed)
                return 0
            }) else {
                context.expect(false, "the sleeper starts")
                return
            }
            while !isBlocked(sleeper) {
                Threads.yield()
            }
            context.expect((try? Threads.end(sleeper)) != nil, "it ends")
            Clock.sleep(milliseconds: 60)
            context.expect(!woke.load(ordering: .relaxed), "it never woke")
            context.expect(Threads.state(of: sleeper) == .finished, "it stays finished")
            context.expect((try? Threads.join(sleeper)) == .ended, "joining it says it was ended")
        }

        run.test("a thread waiting on a queue ends, and the queue keeps its next item") { context in
            let queue = BoundedQueue<2, Int>()
            var taken = 0
            guard let taker = try? Threads.start(name: "taker", {
                taken = queue.take()
                return 0
            }) else {
                context.expect(false, "the taker starts")
                return
            }
            while Threads.state(of: taker) != .blocked(.item(ObjectIdentifier(queue))) {
                Threads.yield()
            }
            context.expect((try? Threads.end(taker)) != nil, "it ends")
            context.expect(queue.add(4), "an item is added")
            Threads.yield()
            context.expect(queue.count == 1, "the ended thread didn't take it")
            context.expect(taken == 0, "nor did it run")
            context.expect(queue.take() == 4, "the next taker gets it")
            context.expect((try? Threads.join(taker)) == .ended, "joining it says it was ended")
        }

        run.test("ending a thread wakes what's joining it") { context in
            var joined: ThreadEnd?
            guard let target = try? Threads.start(name: "target", {
                Clock.sleep(milliseconds: 1000)
                return 1
            }) else {
                context.expect(false, "the target starts")
                return
            }
            guard let joiner = try? Threads.start(name: "joiner", {
                let end = try? Threads.join(target)
                shared.withLock { joined = end }
                return 0
            }) else {
                context.expect(false, "the joiner starts")
                return
            }
            while Threads.state(of: joiner) != .blocked(.ending(target)) {
                Threads.yield()
            }
            let before = Clock.ticks
            context.expect((try? Threads.end(target)) != nil, "the target ends")
            _ = try? Threads.join(joiner)
            context.expect(shared.withLock { joined } == .ended, "the joiner was told it was ended")
            context.expect(Clock.ticks - before < 10, "at once, not after its sleep")
            context.expect(Threads.state(of: target) == nil, "the joiner gave its entry back")
        }

        run.test("a thread joining another can be ended, and the other sleeps on") { context in
            guard let target = try? Threads.start(name: "target", {
                Clock.sleep(milliseconds: 1000)
                return 0
            }), let joiner = try? Threads.start(name: "joiner", {
                _ = try? Threads.join(target)
                return 0
            }) else {
                context.expect(false, "both start")
                return
            }
            while Threads.state(of: joiner) != .blocked(.ending(target)) || sleepsUntil(target) == nil {
                Threads.yield()
            }
            context.expect((try? Threads.end(joiner)) != nil, "the joiner ends")
            context.expect(sleepsUntil(target) != nil, "the target sleeps on")
            context.expect((try? Threads.end(target)) != nil, "the target ends")
            context.expect((try? Threads.join(joiner)) == .ended, "the joiner was ended")
            context.expect((try? Threads.join(target)) == .ended, "so was the target")
        }

        run.test("a detached thread gives its entry back as it's ended") { context in
            let countBefore = Threads.count
            guard let sleeper = try? Threads.start(name: "sleeper", {
                Clock.sleep(milliseconds: 1000)
                return 0
            }) else {
                context.expect(false, "the sleeper starts")
                return
            }
            context.expect((try? Threads.detach(sleeper)) != nil, "it detaches")
            context.expect((try? Threads.end(sleeper)) != nil, "it ends")
            context.expect(Threads.state(of: sleeper) == nil, "its entry is free")
            context.expect(Threads.count == countBefore, "the table holds what it did before")
        }

        run.test("a thread that hasn't started has its closure released") { context in
            Tracker.released = false
            // Pinned to this core, with interrupts off, the thread can't
            // start before it's ended.
            let (thread, releasedBeforeEnd) = withInterruptsDisabled { () -> (ThreadID?, Bool) in
                let thread: ThreadID?
                do {
                    let tracker = Tracker()
                    thread = try? Threads.start(name: "unstarted", onCore: Cores.current) {
                        _ = tracker
                        return 0
                    }
                }
                let releasedBeforeEnd = Tracker.released
                if let thread {
                    _ = try? Threads.end(thread)
                }
                return (thread, releasedBeforeEnd)
            }
            guard let thread else {
                context.expect(false, "the thread starts")
                return
            }
            context.expect(!releasedBeforeEnd, "its closure held the tracker")
            context.expect(Tracker.released, "ending it released the closure")
            context.expect((try? Threads.join(thread)) == .ended, "joining it says it was ended")
        }

        run.test("the boot thread, the idle thread, and the caller can't be ended") { context in
            context.expect(endError(Threads.boot) == .notEndable, "the boot thread")
            context.expect(endError(Threads.idle) == .notEndable, "the idle thread")
            var fromThread: ThreadError?
            guard let thread = try? Threads.start(name: "self", {
                fromThread = endError(Threads.current)
                return 0
            }) else {
                context.expect(false, "the thread starts")
                return
            }
            _ = try? Threads.join(thread)
            context.expect(fromThread == .endingItself, "a thread ending itself")
        }

        run.test("an ended or gone thread is left as it is") { context in
            guard let thread = try? Threads.start(name: "quick", { 6 }) else {
                context.expect(false, "the thread starts")
                return
            }
            while Threads.state(of: thread) != .finished {
                Threads.yield()
            }
            context.expect(endError(thread) == nil, "ending a finished thread does nothing")
            context.expect((try? Threads.join(thread)) == .returned(status: 6), "it keeps how it ended")
            context.expect(endError(thread) == .noSuchThread, "a joined thread is gone")
        }
    }

    /// What `Threads.end(_:)` threw for `thread`, or nil if it didn't.
    private static func endError(_ thread: ThreadID) -> ThreadError? {
        do throws(ThreadError) {
            try Threads.end(thread)
            return nil
        } catch {
            return error
        }
    }

    /// Whether `thread` is blocked, for any reason.
    private static func isBlocked(_ thread: ThreadID) -> Bool {
        if case .blocked = Threads.state(of: thread) {
            return true
        }
        return false
    }

    /// The tick `thread` sleeps until, or nil if it isn't sleeping.
    private static func sleepsUntil(_ thread: ThreadID) -> UInt? {
        if case .blocked(.time(let tick)) = Threads.state(of: thread) {
            return tick
        }
        return nil
    }
}
