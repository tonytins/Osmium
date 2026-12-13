/// A thread that ends with no other thread ready to run stops the kernel
/// with a reason, rather than switching to nothing. Only the boot thread
/// can get there, by calling `Threads.exit(status:)`, since it's always ready
/// while any other thread runs.
enum Suite {
    static let name: StaticString = "NoReadyThread"

    static func run(_ run: inout TestRun) {
        run.test("the boot thread exiting alone panics") { context in
            context.expectPanic("No thread is ready to run.")
            Threads.exit(status: 0)
        }
    }
}
