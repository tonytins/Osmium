/// A PVH start_info the kernel can't read stops it with a panic that says
/// why, rather than letting it run without knowing its memory.
enum Suite {
    static let name: StaticString = "BadStartInfo"

    static func run(_ run: inout TestRun) {
        run.test("an unreadable start_info panics") { context in
            // The scratch buffer is zeroed .bss, so it has no magic number.
            let scratch = fixture_scratch_address()
            context.expectPanic("Can't read PVH's start_info.")
            _ = readMemoryMap(startInfoAt: scratch, readable: scratch..<(scratch + UInt(fixture_scratch_size())))
        }
    }
}
