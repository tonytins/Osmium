/// Releasing a spin lock this core doesn't hold would let two cores into
/// what it guards, so it panics instead.
enum Suite {
    static let name: StaticString = "SpinLockNotHeld"

    private static let lock = SpinLock()

    static func run(_ run: inout TestRun) {
        run.test("releasing a lock that isn't held panics") { context in
            context.expectPanic("A core released a spin lock it doesn't hold.")
            withInterruptsDisabled {
                lock.release()
            }
        }
    }
}
