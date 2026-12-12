/// Freeing pages that aren't allocated stops the kernel with a panic that
/// says why, rather than handing the same pages out twice.
enum Suite {
    static let name: StaticString = "BadPageFree"

    static func run(_ run: inout TestRun) {
        run.test("freeing a page twice panics") { context in
            guard let address = pageAllocator.allocate(pages: 1) else {
                context.expect(false, "a page")
                return
            }
            pageAllocator.free(address)
            context.expectPanic("Can't free these pages.")
            pageAllocator.free(address)
        }
    }
}
