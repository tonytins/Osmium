/// Running out of stack faults on the unmapped guard page under it, and is
/// reported as a stack overflow rather than as an unexplained fault or
/// silently writing over what's below the stack.
enum Suite {
    static let name: StaticString = "StackOverflow"

    static func run(_ run: inout TestRun) {
        run.test("unbounded recursion panics") { context in
            context.expectPanic("Stack overflow.")
            // The linker picks the starting depth, so the compiler can't
            // see that the recursion never ends.
            Console.write(decimal: descend(kernel_image_start()))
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
