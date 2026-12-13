/// Taking a spin lock with interrupts on would let an interrupt handler on
/// the same core wait forever for it, so it panics, as Haiku's do.
enum Suite {
    static let name: StaticString = "SpinLockInterruptsOn"

    private static let lock = SpinLock()

    static func run(_ run: inout TestRun) {
        run.test("acquiring with interrupts on panics") { context in
            context.expect(arch_interrupts_enabled(), "interrupts are on")
            context.expectPanic("A spin lock was taken with interrupts on.")
            lock.acquire()
        }
    }
}
