/// A spin lock another core never releases stops the kernel with a reason,
/// rather than leaving this one spinning forever. Only the first core runs,
/// so the lock is marked as held by core 1 by hand.
enum Suite {
    static let name: StaticString = "SpinLockHeldTooLong"

    private static let lock = SpinLock()

    static func run(_ run: inout TestRun) {
        run.test("a lock held by a core that never lets go panics") { context in
            lock.pretendHeld(byCore: 1)
            context.expectPanic("A spin lock was held too long.")
            lock.withLock {}
        }
    }
}
