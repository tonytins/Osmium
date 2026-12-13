/// Spin locks on one core: interrupts while one is held, nesting, and
/// letting go when the body throws. What happens when one is misused is
/// in the SpinLockTakenTwice, SpinLockHeldTooLong, SpinLockInterruptsOn,
/// and SpinLockNotHeld suites.
enum Suite {
    static let name: StaticString = "SpinLock"

    private static let outer = SpinLock()
    private static let inner = SpinLock()

    static func run(_ run: inout TestRun) {
        run.test("holding a lock turns interrupts off, and back on") { context in
            context.expect(arch_interrupts_enabled(), "on before")
            let (enabled, held) = outer.withLock { (arch_interrupts_enabled(), outer.isHeldHere) }
            context.expect(!enabled, "off while it's held")
            context.expect(held, "held by this core inside")
            context.expect(!outer.isHeldHere, "released after")
            context.expect(arch_interrupts_enabled(), "on after")
        }
        run.test("a lock taken with interrupts off leaves them off") { context in
            let enabled = withInterruptsDisabled {
                outer.withLock {}
                return arch_interrupts_enabled()
            }
            context.expect(!enabled, "still off once it's released")
            context.expect(arch_interrupts_enabled(), "on after the critical section")
        }
        run.test("different locks nest") { context in
            let (innerHeld, outerHeld) = outer.withLock {
                inner.withLock { (inner.isHeldHere, outer.isHeldHere) }
            }
            context.expect(innerHeld && outerHeld, "both held inside")
            context.expect(!inner.isHeldHere && !outer.isHeldHere, "both released")
        }
        run.test("a lock is released when its body throws") { context in
            var threw = false
            do throws(ThreadError) {
                try outer.withLock { () throws(ThreadError) in throw .tableFull }
            } catch {
                threw = error == .tableFull
            }
            context.expect(threw, "the error comes out")
            context.expect(!outer.isHeldHere, "released")
            context.expect(arch_interrupts_enabled(), "and interrupts are on again")
        }
        run.test("acquire and release pair up by hand") { context in
            let interrupts = arch_disable_interrupts()
            outer.acquire()
            let held = outer.isHeldHere
            outer.release()
            arch_restore_interrupts(interrupts)
            context.expect(held, "held between them")
            context.expect(!outer.isHeldHere, "released after")
        }
    }
}
