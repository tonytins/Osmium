/// The thread table and the stack pool it hands out, as `linker.ld` lays
/// them out.
enum Suite {
    static let name: StaticString = "Threads"

    static func run(_ run: inout TestRun) {
        run.test("the pool has a stack for every thread but the boot thread") { context in
            context.expect(StackPool.count == Threads.capacity - 1, "the pool's count matches the table")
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
            context.expect(Threads.table[Threads.bootThread].state == .running, "it's running")
            context.expect(Threads.table[Threads.bootThread].stackSlot == nil, "on the boot stack")
            var others = 0
            for index in 1..<Threads.capacity where Threads.table[index].state != .free {
                others += 1
            }
            context.expect(others == 0, "every other entry is free")
        }
    }
}
