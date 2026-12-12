/// Freeing heap memory twice stops the kernel with a panic that says why,
/// rather than handing the same block out twice.
enum Suite {
    static let name: StaticString = "BadHeapFree"

    static func run(_ run: inout TestRun) {
        run.test("freeing a block twice panics") { context in
            // Two blocks, so the page stays with the heap after the first free.
            let keep = UnsafeMutableRawPointer.allocate(byteCount: 32, alignment: 8)
            let pointer = UnsafeMutableRawPointer.allocate(byteCount: 32, alignment: 8)
            pointer.deallocate()
            context.expectPanic("Can't free this heap memory.")
            pointer.deallocate()
            keep.deallocate()
        }
    }
}
