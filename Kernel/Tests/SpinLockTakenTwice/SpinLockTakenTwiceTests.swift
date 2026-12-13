/// A core taking a spin lock it already holds would wait for itself
/// forever, so it panics at once instead, as Haiku's do.
enum Suite {
    static let name: StaticString = "SpinLockTakenTwice"

    private static let lock = SpinLock()

    static func run(_ run: inout TestRun) {
        run.test("taking a held lock again panics") { context in
            context.expectPanic("A core took a spin lock it already holds.")
            lock.withLock {
                lock.withLock {}
            }
        }
    }
}
