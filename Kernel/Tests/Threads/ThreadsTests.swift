/// Threads: the table and the stack pool it hands out, switching between
/// threads, and how threads end and give their entries back.
///
/// These tests check the switches threads ask for, so the suite stops the
/// timer first, and nothing preempts them: what each test expects to
/// happen between two switches always does. The `Preemption` suite checks
/// threads with the timer running.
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
            guard let thread = try? Threads.start(name: "once", { ran = true; return 7 }) else {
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
            guard let thread = try? Threads.start(name: "slow", {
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
            guard let thread = try? Threads.start(name: "stack", {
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
            let first = try? Threads.start(name: "first") {
                for _ in 0..<3 {
                    turns.append(1)
                    Threads.yield()
                }
                return 0
            }
            let second = try? Threads.start(name: "second") {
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
            let first = try? Threads.start(name: "first") {
                survived.first = registers_survive_switch(0xA1A1_0000_0000_0001, yieldFromAssembly)
                return 0
            }
            let second = try? Threads.start(name: "second") {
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
            guard let thread = try? Threads.start(name: "named", { 0 }) else {
                context.expect(false, "the thread starts")
                return
            }
            context.expect(Threads.name(of: thread)?.matches("named") == true, "a thread has the name it started with")
            _ = try? Threads.join(thread)
        }

        run.test("joined entries are reused, for more threads than the table holds") { context in
            var first: ThreadID?
            for index in 0..<(3 * Threads.capacity) {
                guard let thread = try? Threads.start(name: "reused", { index }) else {
                    context.expect(false, "every thread starts")
                    return
                }
                if first == nil {
                    first = thread
                }
                context.expect((try? Threads.join(thread)) == .returned(status: index), "each gives its own status")
            }
            context.expect(otherThreads() == 0, "every entry is free again")
            guard let first, let again = try? Threads.start(name: "again", { 0 }) else {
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
                guard let thread = try? Threads.start(name: "detached", { ran += 1; return 0 }),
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
            guard let thread = try? Threads.start(name: "ended", { 0 }) else {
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
            guard let thread = try? Threads.start(name: "exits", {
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
            guard let thread = try? Threads.start(name: "refused", {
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

            guard let detached = try? Threads.start(name: "detached", { Threads.yield(); return 0 }),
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
                    started.append(try Threads.start(name: "filler") { 0 })
                } catch {
                    refusal = error
                }
            }
            context.expect(refusal == .tableFull, "the table is full")
            context.expect(started.count == Threads.capacity - 2, "every entry but the boot and idle threads' was taken")
            for thread in started {
                _ = try? Threads.join(thread)
            }
            context.expect(otherThreads() == 0, "joining them all frees the table")
        }
    }

    /// How many threads there are besides the boot and idle threads.
    private static func otherThreads() -> Int {
        Threads.count - 2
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
