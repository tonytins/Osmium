/// Boot.S leaves the guard page under every stack in the thread pool
/// unmapped, so running off the bottom of one faults and is reported as a
/// stack overflow, naming the slot.
enum Suite {
    static let name: StaticString = "ThreadStackGuard"

    static func run(_ run: inout TestRun) {
        run.test("writing below the last pool stack panics") { context in
            context.expectPanic("Stack overflow.")
            // The last slot, so a guard loop that stops early is caught.
            // fault_on_stack moves the stack pointer to the bottom of the
            // stack and writes below it, into the guard page.
            fault_on_stack(StackPool.guardPage(StackPool.count - 1) + pageSize)
        }
    }
}
