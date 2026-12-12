/// Running out of memory stops the kernel with a panic that says how much
/// was asked for, rather than a bare Swift runtime trap.
enum Suite {
    static let name: StaticString = "OutOfMemory"

    static func run(_ run: inout TestRun) {
        run.test("asking for more than there is panics") { context in
            context.expectPanic("Out of memory.")
            // Through Swift's own allocation path, as a class or array would.
            let pointer = UnsafeMutableRawPointer.allocate(byteCount: 1 << 40, alignment: 8)
            pointer.deallocate()
        }
    }
}
