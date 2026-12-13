/// An interrupt nothing handles reaches the interrupt handler and stops
/// the kernel with a panic that names it, rather than being dropped or
/// mistaken for a CPU exception.
enum Suite {
    static let name: StaticString = "UnexpectedInterrupt"

    static func run(_ run: inout TestRun) {
        run.test("an interrupt nothing handles panics") { context in
            context.expectPanic("Unexpected interrupt")
            Platform.interruptSelf()
            // Interrupts are on, so it arrives here or before. If it never
            // arrives, this waits until the runner's timeout.
            Platform.waitForInterrupt()
        }
    }
}
