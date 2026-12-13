/// A thread that ends when no other thread could ever run again, only the
/// idle thread, stops the kernel with a reason rather than idling forever.
/// The boot thread gets there by ending while it's the only other thread.
enum Suite {
    static let name: StaticString = "NoThreadLeft"

    static func run(_ run: inout TestRun) {
        run.test("the boot thread ending alone panics") { context in
            context.expectPanic("No thread is left to run.")
            Threads.exit(status: 0)
        }
    }
}
