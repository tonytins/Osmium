import Synchronization

/// Threads: the table and the stack pool it hands out, switching between
/// threads, and how threads end and give their entries back.
///
/// Most of these tests check the switches threads ask for, so the suite
/// stops the first core's timer, and pins their threads to that core,
/// where the boot thread runs: nothing preempts them, and no other core
/// runs them, so what each test expects to happen between two switches
/// always does. The `Preemption` suite checks threads with the timer
/// running, and the last tests here threads on the other cores.
enum Suite {
    static let name: StaticString = "Threads"

    static func run(_ run: inout TestRun) {
        Platform.stopTimer()
        run.test("the pool has a stack for every thread but the boot thread") { context in
            context.expect(StackPool.count == Threads.capacity - 1, "the pool's count matches the table")
            context.expect(Threads.capacity == Int(THREAD_TABLE_CAPACITY), "the table matches Bridge.h")
        }
        run.test("each slot is a guard page and a 32 KiB stack") { context in
            context.expect(StackPool.slotSize == pageSize + 32 * 1024, "the slot size")
            context.expect(StackPool.guardPage(0) % pageSize == 0, "the pool starts on a page")
            context.expect(StackPool.top(0) == StackPool.guardPage(1), "slots are next to each other")
            context.expect(StackPool.top(StackPool.count - 1) == thread_stacks_end_address(), "the last slot ends the pool")
        }
        run.test("the pool is inside the kernel image") { context in
            context.expect(StackPool.guardPage(0) >= kernel_image_start(), "after the start")
            context.expect(thread_stacks_end_address() <= kernel_image_end(), "before the end")
        }
        run.test("guard pages are named by their stack") { context in
            context.expect(GuardedStack(guardPageHolding: stack_guard_address()) == .boot, "the boot stack")
            context.expect(GuardedStack(guardPageHolding: exception_stack_guard_address() + pageSize - 1) == .exception, "the exception stack")
            context.expect(GuardedStack(guardPageHolding: StackPool.guardPage(0)) == .thread(slot: 0), "the first slot")
            let last = StackPool.count - 1
            context.expect(GuardedStack(guardPageHolding: StackPool.guardPage(last) + 8) == .thread(slot: last), "the last slot")
        }
        run.test("addresses outside guard pages aren't") { context in
            context.expect(GuardedStack(guardPageHolding: StackPool.guardPage(0) + pageSize) == nil, "a stack's lowest byte")
            context.expect(GuardedStack(guardPageHolding: StackPool.top(0) - 1) == nil, "a stack's highest byte")
            if case .thread = GuardedStack(guardPageHolding: thread_stacks_end_address()) {
                context.expect(false, "past the pool")
            }
            context.expect(GuardedStack(guardPageHolding: kernel_image_start()) == nil, "the kernel's code")
        }

        run.test("the boot thread runs, and the idle thread waits") { context in
            context.expect(Threads.current == Threads.boot, "the boot thread is current")
            context.expect(Threads.state(of: Threads.boot) == .running, "it's running")
            context.expect(Threads.name(of: Threads.boot)?.matches("boot") == true, "it's called boot")
            context.expect(Threads.stackSlot(of: Threads.boot) == nil, "on the boot stack")
            context.expect(Threads.state(of: Threads.idle) == .ready, "the idle thread is ready")
            context.expect(Threads.name(of: Threads.idle)?.matches("idle") == true, "it's called idle")
            context.expect(Threads.stackSlot(of: Threads.idle) == 0, "it has the first pool slot")
            for core in 1..<Cores.count {
                context.expect(Threads.idle(ofCore: core).entry == 1 + core, "each core has its own, in order")
                context.expect(Threads.core(running: Threads.idle(ofCore: core)) == core, "resting on its core")
            }
            context.expect(otherThreads() == 0, "every other entry is free")
        }

        run.test("yielding with nothing else ready doesn't run the idle thread") { context in
            // The idle thread waits for an interrupt each time it runs,
            // and with the timer stopped none comes, so a yield that ran
            // it would never return, and the suite would time out.
            for _ in 0..<1000 {
                Threads.yield()
            }
            context.expect(Threads.current == Threads.boot, "the boot thread carries on")
        }

        run.test("a started thread runs when the boot thread yields") { context in
            var ran = false
            guard let thread = try? Threads.start(name: "once", onCore: 0, { ran = true; return 7 }) else {
                context.expect(false, "the thread starts")
                return
            }
            context.expect(Threads.state(of: thread) == .ready, "it's ready")
            context.expect(!ran, "it hasn't run before the yield")
            Threads.yield()
            context.expect(ran, "it ran during the yield")
            context.expect(Threads.state(of: thread) == .finished, "it finished")
            context.expect(Threads.current == Threads.boot, "the boot thread runs again")
            context.expect((try? Threads.join(thread)) == .returned(status: 7), "join gives its status")
            context.expect(Threads.state(of: thread) == nil, "joining gave its entry back")
        }

        run.test("join waits for a thread to end") { context in
            guard let thread = try? Threads.start(name: "slow", onCore: 0, {
                for _ in 0..<5 {
                    Threads.yield()
                }
                return 3
            }) else {
                context.expect(false, "the thread starts")
                return
            }
            context.expect((try? Threads.join(thread)) == .returned(status: 3), "its status, after it ended")
        }

        run.test("a thread runs on its own stack") { context in
            var stackAddress: UInt = 0
            guard let thread = try? Threads.start(name: "stack", onCore: 0, {
                var local: UInt = 0
                withUnsafeMutablePointer(to: &local) { stackAddress = UInt(bitPattern: $0) }
                return 0
            }), let slot = Threads.stackSlot(of: thread) else {
                context.expect(false, "the thread starts")
                return
            }
            _ = try? Threads.join(thread)
            context.expect(stackAddress > StackPool.guardPage(slot) + pageSize, "above its guard page")
            context.expect(stackAddress < StackPool.top(slot), "below its stack's top")
        }

        run.test("threads take turns when they yield") { context in
            var turns: [Int] = []
            let first = try? Threads.start(name: "first", onCore: 0) {
                for _ in 0..<3 {
                    turns.append(1)
                    Threads.yield()
                }
                return 0
            }
            let second = try? Threads.start(name: "second", onCore: 0) {
                for _ in 0..<3 {
                    turns.append(2)
                    Threads.yield()
                }
                return 0
            }
            guard let first, let second else {
                context.expect(false, "both threads start")
                return
            }
            _ = try? Threads.join(first)
            _ = try? Threads.join(second)
            context.expect(turns == [1, 2, 1, 2, 1, 2], "they alternate")
        }

        run.test("registers a function keeps survive a switch") { context in
            // Three threads fill the registers a function must keep, and
            // the rounding mode, each with its own pattern, and yield to
            // one another before checking them, so each switch has to put
            // back what the others overwrote.
            var survived = (first: UInt64(0), second: UInt64(0))
            let first = try? Threads.start(name: "first", onCore: 0) {
                survived.first = registers_survive_switch(0xA1A1_0000_0000_0001, yieldFromAssembly)
                return 0
            }
            let second = try? Threads.start(name: "second", onCore: 0) {
                survived.second = registers_survive_switch(0xB2B2_0000_0000_0002, yieldFromAssembly)
                return 0
            }
            guard let first, let second else {
                context.expect(false, "both threads start")
                return
            }
            let boot = registers_survive_switch(0xC3C3_0000_0000_0003, yieldFromAssembly)
            _ = try? Threads.join(first)
            _ = try? Threads.join(second)
            context.expect(boot == 1, "the boot thread's survive")
            context.expect(survived.first == 1, "the first thread's survive")
            context.expect(survived.second == 1, "the second thread's survive")
        }

        run.test("names are kept, up to 32 bytes") { context in
            context.expect(ThreadName("shell").matches("shell"), "a short name")
            let long = ThreadName("abcdefghijklmnopqrstuvwxyz0123456789")
            context.expect(long.matches("abcdefghijklmnopqrstuvwxyz012345"), "the first 32 bytes of a long one")
            // 31 bytes, then "é", which is 2 bytes and doesn't fit whole.
            let cut = ThreadName("abcdefghijklmnopqrstuvwxyz01234é")
            context.expect(cut.matches("abcdefghijklmnopqrstuvwxyz01234"), "cut before a character that doesn't fit")
            guard let thread = try? Threads.start(name: "named", onCore: 0, { 0 }) else {
                context.expect(false, "the thread starts")
                return
            }
            context.expect(Threads.name(of: thread)?.matches("named") == true, "a thread has the name it started with")
            _ = try? Threads.join(thread)
        }

        run.test("joined entries are reused, for more threads than the table holds") { context in
            var first: ThreadID?
            for index in 0..<(3 * Threads.capacity) {
                guard let thread = try? Threads.start(name: "reused", onCore: 0, { index }) else {
                    context.expect(false, "every thread starts")
                    return
                }
                if first == nil {
                    first = thread
                }
                context.expect((try? Threads.join(thread)) == .returned(status: index), "each gives its own status")
            }
            context.expect(otherThreads() == 0, "every entry is free again")
            guard let first, let again = try? Threads.start(name: "again", onCore: 0, { 0 }) else {
                context.expect(false, "another thread starts")
                return
            }
            context.expect(again.entry == first.entry, "the same entry is used again")
            context.expect(Threads.state(of: first) == nil, "the old ID doesn't name the new thread")
            context.expect(Threads.name(of: first) == nil, "or its name")
            _ = try? Threads.join(again)
        }

        run.test("detached threads give their entries back as they end") { context in
            var ran = 0
            for _ in 0..<(3 * Threads.capacity) {
                guard let thread = try? Threads.start(name: "detached", onCore: 0, { ran += 1; return 0 }),
                      (try? Threads.detach(thread)) != nil else {
                    context.expect(false, "every thread starts and detaches")
                    return
                }
                Threads.yield()
                context.expect(Threads.state(of: thread) == nil, "its entry is free once it ends")
            }
            context.expect(ran == 3 * Threads.capacity, "every one ran")
            context.expect(otherThreads() == 0, "every entry is free again")
        }

        run.test("detaching a thread that has ended gives its entry back") { context in
            guard let thread = try? Threads.start(name: "ended", onCore: 0, { 0 }) else {
                context.expect(false, "the thread starts")
                return
            }
            Threads.yield()
            context.expect(Threads.state(of: thread) == .finished, "it ended")
            context.expect((try? Threads.detach(thread)) != nil, "it detaches")
            context.expect(Threads.state(of: thread) == nil, "its entry is free")
        }

        run.test("a thread can end itself with a status") { context in
            var after = false
            guard let thread = try? Threads.start(name: "exits", onCore: 0, {
                endWithStatus(42)
                after = true
                return 0
            }) else {
                context.expect(false, "the thread starts")
                return
            }
            context.expect((try? Threads.join(thread)) == .returned(status: 42), "the status it ended with")
            context.expect(!after, "nothing after exit ran")
        }

        run.test("what can't be joined or detached is refused") { context in
            context.expect(thrown { () throws(ThreadError) in try Threads.join(Threads.boot) } == .joiningItself, "the boot thread joining itself")
            context.expect(thrown { () throws(ThreadError) in try Threads.detach(Threads.boot) } == .notJoinable, "detaching the boot thread")
            context.expect(thrown { () throws(ThreadError) in try Threads.join(Threads.idle) } == .notJoinable, "joining the idle thread")
            context.expect(thrown { () throws(ThreadError) in try Threads.detach(Threads.idle) } == .notJoinable, "detaching the idle thread")
            var fromThread: (joinBoot: ThreadError?, joinSelf: ThreadError?) = (nil, nil)
            guard let thread = try? Threads.start(name: "refused", onCore: 0, {
                fromThread.joinBoot = thrown { () throws(ThreadError) in try Threads.join(Threads.boot) }
                fromThread.joinSelf = thrown { () throws(ThreadError) in try Threads.join(Threads.current) }
                return 0
            }) else {
                context.expect(false, "the thread starts")
                return
            }
            _ = try? Threads.join(thread)
            context.expect(fromThread.joinBoot == .notJoinable, "a thread joining the boot thread")
            context.expect(fromThread.joinSelf == .joiningItself, "a thread joining itself")
            context.expect(thrown { () throws(ThreadError) in try Threads.join(thread) } == .noSuchThread, "joining a thread already joined")
            context.expect(thrown { () throws(ThreadError) in try Threads.detach(thread) } == .noSuchThread, "detaching a thread already joined")

            guard let detached = try? Threads.start(name: "detached", onCore: 0, { Threads.yield(); return 0 }),
                  (try? Threads.detach(detached)) != nil else {
                context.expect(false, "a thread starts and detaches")
                return
            }
            context.expect(thrown { () throws(ThreadError) in try Threads.join(detached) } == .notJoinable, "joining a detached thread")
            context.expect(thrown { () throws(ThreadError) in try Threads.detach(detached) } == .notJoinable, "detaching it again")
            while Threads.state(of: detached) != nil {
                Threads.yield()
            }
        }

        run.test("a full table refuses another thread") { context in
            var started: [ThreadID] = []
            var refusal: ThreadError?
            while refusal == nil {
                do throws(ThreadError) {
                    started.append(try Threads.start(name: "filler", onCore: 0) { 0 })
                } catch {
                    refusal = error
                }
            }
            context.expect(refusal == .tableFull, "the table is full")
            context.expect(started.count == Threads.capacity - 1 - Cores.count, "every entry but the boot and idle threads' was taken")
            for thread in started {
                _ = try? Threads.join(thread)
            }
            context.expect(otherThreads() == 0, "joining them all frees the table")
        }

        run.test("threads run on the other cores at once") { context in
            // Each spins until all of them have arrived, which only happens
            // if each has a core of its own. The boot thread spins on the
            // first core, whose timer is stopped, rather than blocking, so
            // they can only run on the others.
            let others = Cores.count - 1
            arrived.store(0, ordering: .relaxed)
            finished.store(0, ordering: .relaxed)
            var threads: [ThreadID] = []
            for _ in 0..<others {
                guard let thread = try? Threads.start(name: "parallel", {
                    let core = Cores.current
                    arrived.wrappingAdd(1, ordering: .relaxed)
                    while arrived.load(ordering: .relaxed) < others {}
                    finished.wrappingAdd(1, ordering: .relaxed)
                    return core
                }) else {
                    context.expect(false, "every thread starts")
                    return
                }
                threads.append(thread)
            }
            while finished.load(ordering: .relaxed) < threads.count {}
            var cores: [Int] = []
            for thread in threads {
                if case .returned(let core) = try? Threads.join(thread) {
                    cores.append(core)
                }
            }
            context.expect(cores.count == others, "every one ends")
            context.expect(!cores.contains(0), "none on the first core")
            context.expect(Set(cores).count == others, "each on its own core")
        }

        run.test("a resting core takes a new thread before its next tick") { context in
            // Without the wake interrupt, a resting core would find the
            // thread only at its next tick, which is counted before the
            // thread runs. A tick can still land in between by chance, so
            // most tries, not all, must start within the same tick.
            var sameTick = 0
            for _ in 0..<10 {
                var before = InlineArray<8, UInt>(repeating: 0)
                for core in 0..<Cores.count {
                    before[core] = Cores.ticks(of: core)
                }
                started.store(-1, ordering: .relaxed)
                guard let thread = try? Threads.start(name: "woken", {
                    let core = Cores.current
                    started.store(core, ordering: .relaxed)
                    return Int(Cores.ticks(of: core))
                }) else {
                    context.expect(false, "the thread starts")
                    return
                }
                // Spinning keeps the first core busy, so another core takes it.
                while started.load(ordering: .relaxed) < 0 {}
                let core = started.load(ordering: .relaxed)
                if case .returned(let ticks) = try? Threads.join(thread), core != 0, UInt(ticks) == before[core] {
                    sameTick += 1
                }
            }
            context.expect(sameTick >= 6, "most start within the tick")
        }

        run.test("a pinned thread runs only on its core") { context in
            var ranOn: [Int] = []
            guard let thread = try? Threads.start(name: "pinned", onCore: 2, {
                for _ in 0..<20 {
                    ranOn.append(Cores.current)
                    Threads.yield()
                }
                return 0
            }) else {
                context.expect(false, "the thread starts")
                return
            }
            _ = try? Threads.join(thread)
            context.expect(ranOn.count == 20 && ranOn.allSatisfy { $0 == 2 }, "always core 2")
        }

        run.test("ending a thread running on another core") { context in
            arrived.store(0, ordering: .relaxed)
            guard let spinner = try? Threads.start(name: "spinner", {
                arrived.store(1, ordering: .relaxed)
                while true {}
            }) else {
                context.expect(false, "the spinner starts")
                return
            }
            while arrived.load(ordering: .relaxed) == 0 {}
            let core = Threads.core(running: spinner)
            context.expect(core != nil && core != 0, "it's running on another core")
            context.expect((try? Threads.end(spinner)) != nil, "it ends")
            context.expect(Threads.state(of: spinner) == .finished, "it has ended once end returns")
            context.expect((try? Threads.join(spinner)) == .ended, "joining it says it was ended")
        }
    }

    /// Counts the threads that have arrived, read in loops that never yield.
    private static let arrived = Atomic<Int>(0)

    /// Counts the threads that have finished, and the core a thread started
    /// on, or -1, read in loops that never yield.
    private static let finished = Atomic<Int>(0)
    private static let started = Atomic<Int>(0)

    /// How many threads there are besides the boot and idle threads.
    private static func otherThreads() -> Int {
        Threads.count - 1 - Cores.count
    }

    /// The error `body` throws, or nil if it doesn't.
    private static func thrown<Result>(_ body: () throws(ThreadError) -> Result) -> ThreadError? {
        do {
            _ = try body()
            return nil
        } catch {
            return error
        }
    }
}

/// Ends the running thread from a function it called.
@inline(never)
private func endWithStatus(_ status: Int) {
    Threads.exit(status: status)
}

/// `Threads.yield()` as a C function, for `registers_survive_switch`.
private let yieldFromAssembly: @convention(c) () -> Void = {
    Threads.yield()
}
