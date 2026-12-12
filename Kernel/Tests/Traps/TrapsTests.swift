/// A Swift runtime trap reaches the exception handler and is reported as
/// one, rather than as an unknown instruction.
enum Suite {
    static let name: StaticString = "Traps"

    static func run(_ run: inout TestRun) {
        run.test("a failed precondition panics") { context in
            context.expectPanic("Swift runtime trap")
            // The linker picks this address, so the compiler can't remove
            // the check as always true or always false.
            precondition(kernel_image_start() == 0, "probe")
        }
    }
}
