/// A thread that runs out of stack faults on the guard page under its
/// stack, and is reported as a stack overflow, naming the stack's slot
/// and, on the panic's last line, the thread.
enum Suite {
    static let name: StaticString = "ThreadStackOverflow"

    static func run(_ run: inout TestRun) {
        run.test("unbounded recursion in a thread panics") { context in
            guard let thread = try? Threads.start(name: "deep", {
                // The linker picks the starting depth, so the compiler
                // can't see that the recursion never ends.
                Int(bitPattern: descend(kernel_image_start()))
            }) else {
                context.expect(false, "the thread starts")
                return
            }
            context.expectPanic("Stack overflow.")
            _ = try? Threads.join(thread)
        }
    }
}

/// Recurses until the stack runs out. Each frame keeps a small array alive
/// across the call, so the recursion can't become a loop, and stays well
/// under the 4 KiB guard page, so it can't step over it.
@inline(never)
private func descend(_ depth: UInt) -> UInt {
    var frame = InlineArray<16, UInt>(repeating: depth)
    guard depth != 0 else { return 0 }
    frame[Int(depth % 16)] = descend(depth &+ 1)
    return frame[Int((depth &* 7) % 16)] &+ frame[Int(depth % 16)]
}
