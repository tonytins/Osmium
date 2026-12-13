/// A fault while the stack pointer points at unmapped memory still reaches
/// the exception handler, which runs on its own stack, and is reported.
enum Suite {
    static let name: StaticString = "BadStack"

    static func run(_ run: inout TestRun) {
        run.test("a fault with an unmapped stack panics") { context in
            #if arch(arm64)
            context.expectPanic("Data abort")
            #else
            context.expectPanic("Page fault")
            #endif
            // 64 GiB: inside both architectures' page tables but past the
            // 128 MiB of RAM the suite boots with, so nothing maps it.
            fault_on_stack(0x10_0000_0000)
        }
    }
}
