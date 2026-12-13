/// Pinning a thread to a core that isn't running would leave it waiting
/// for a core that never takes it, so it panics instead.
enum Suite {
    static let name: StaticString = "BadPin"

    static func run(_ run: inout TestRun) {
        run.test("pinning a thread to a core past the last panics") { context in
            context.expectPanic("A thread was pinned to a core that isn't running.")
            _ = try? Threads.start(name: "nowhere", onCore: Cores.count) { 0 }
        }
    }
}
