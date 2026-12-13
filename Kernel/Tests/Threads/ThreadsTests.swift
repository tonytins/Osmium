/// The thread table and the stack pool it hands out, as `linker.ld` lays
/// them out.
enum Suite {
    static let name: StaticString = "Threads"

    static func run(_ run: inout TestRun) {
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
            context.expect(GuardedStack(guardPageHolding: thread_stacks_end_address()) == nil, "past the pool")
            context.expect(GuardedStack(guardPageHolding: kernel_image_start()) == nil, "the kernel's code")
        }
        run.test("the boot thread is the only one, and running") { context in
            context.expect(Threads.current == Threads.bootThread, "the boot thread is current")
            context.expect(Threads.state(of: Threads.bootThread) == .running, "it's running")
            context.expect(Threads.stackSlot(of: Threads.bootThread) == nil, "on the boot stack")
            context.expect(othersNotFree() == 0, "every other entry is free")
        }

        run.test("a started thread runs when the boot thread yields") { context in
            var ran = false
            guard let thread = Threads.start({ ran = true }) else {
                context.expect(false, "the thread starts")
                return
            }
            context.expect(Threads.state(of: thread) == .ready, "it's ready")
            context.expect(!ran, "it hasn't run before the yield")
            Threads.yield()
            context.expect(ran, "it ran during the yield")
            context.expect(Threads.state(of: thread) == .finished, "it finished")
            context.expect(Threads.current == Threads.bootThread, "the boot thread runs again")
        }

        run.test("a thread runs on its own stack") { context in
            var stackAddress: UInt = 0
            guard let thread = Threads.start({
                var local: UInt = 0
                withUnsafeMutablePointer(to: &local) { stackAddress = UInt(bitPattern: $0) }
            }), let slot = Threads.stackSlot(of: thread) else {
                context.expect(false, "the thread starts")
                return
            }
            Threads.yield()
            context.expect(stackAddress > StackPool.guardPage(slot) + pageSize, "above its guard page")
            context.expect(stackAddress < StackPool.top(slot), "below its stack's top")
        }

        run.test("threads take turns when they yield") { context in
            var turns: [Int] = []
            let first = Threads.start {
                for _ in 0..<3 {
                    turns.append(1)
                    Threads.yield()
                }
            }
            let second = Threads.start {
                for _ in 0..<3 {
                    turns.append(2)
                    Threads.yield()
                }
            }
            guard let first, let second else {
                context.expect(false, "both threads start")
                return
            }
            yieldUntilFinished(first, second)
            context.expect(turns == [1, 2, 1, 2, 1, 2], "they alternate")
        }

        run.test("registers a function keeps survive a switch") { context in
            // Three threads fill the registers a function must keep, and
            // the rounding mode, each with its own pattern, and yield to
            // one another before checking them, so each switch has to put
            // back what the others overwrote.
            var survived = (first: UInt64(0), second: UInt64(0))
            let first = Threads.start { survived.first = registers_survive_switch(0xA1A1_0000_0000_0001, yieldFromAssembly) }
            let second = Threads.start { survived.second = registers_survive_switch(0xB2B2_0000_0000_0002, yieldFromAssembly) }
            guard let first, let second else {
                context.expect(false, "both threads start")
                return
            }
            let boot = registers_survive_switch(0xC3C3_0000_0000_0003, yieldFromAssembly)
            yieldUntilFinished(first, second)
            context.expect(boot == 1, "the boot thread's survive")
            context.expect(survived.first == 1, "the first thread's survive")
            context.expect(survived.second == 1, "the second thread's survive")
        }

        run.test("a full table refuses another thread") { context in
            // Finished threads keep their entries for now, so this takes
            // whatever the tests before it left, and must run last.
            var started = othersNotFree()
            while Threads.start({}) != nil {
                started += 1
            }
            context.expect(started == Threads.capacity - 1, "every entry but the boot thread's is taken")
            context.expect(Threads.start({}) == nil, "the next one is refused")
        }
    }

    /// How many entries other than the boot thread's hold a thread.
    private static func othersNotFree() -> Int {
        var count = 0
        for thread in 1..<Threads.capacity where Threads.state(of: thread) != .free {
            count += 1
        }
        return count
    }

    /// Yields until both threads have finished.
    private static func yieldUntilFinished(_ first: Int, _ second: Int) {
        while Threads.state(of: first) != .finished || Threads.state(of: second) != .finished {
            Threads.yield()
        }
    }
}

/// `Threads.yield()` as a C function, for `registers_survive_switch`.
private let yieldFromAssembly: @convention(c) () -> Void = {
    Threads.yield()
}
