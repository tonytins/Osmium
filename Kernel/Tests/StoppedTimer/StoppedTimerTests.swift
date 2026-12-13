/// A timer that stops ticking stops the kernel with a panic that says so,
/// rather than leaving whatever waits for a tick waiting forever.
enum Suite {
    static let name: StaticString = "StoppedTimer"

    static func run(_ run: inout TestRun) {
        run.test("waiting on a stopped timer panics") { context in
            Platform.stopTimer()
            context.expectPanic("The timer isn't ticking.")
            // A tick already pending when the timer stopped may still
            // arrive and end the first wait, but no more can come.
            Platform.waitForTick()
            Platform.waitForTick()
        }
    }
}
