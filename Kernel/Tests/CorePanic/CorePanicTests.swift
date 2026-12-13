/// A panic on a core other than the first stops the kernel like any other,
/// stopping the rest of the cores, the first included, and names the core.
enum Suite {
    static let name: StaticString = "CorePanic"

    static func run(_ run: inout TestRun) {
        run.test("a thread on another core panics") { context in
            context.expectPanic("Panicked on another core.")
            guard let thread = try? Threads.start(name: "panics", onCore: 2, {
                panic("Panicked on another core.")
            }) else {
                context.expect(false, "the thread starts")
                return
            }
            _ = try? Threads.join(thread)
        }
    }
}
