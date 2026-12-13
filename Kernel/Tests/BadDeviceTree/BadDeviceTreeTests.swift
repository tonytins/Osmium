/// A device tree the kernel can't read stops it with a panic that says
/// why, rather than letting it run without knowing its memory.
enum Suite {
    static let name: StaticString = "BadDeviceTree"

    static func run(_ run: inout TestRun) {
        run.test("an unreadable device tree panics") { context in
            // The scratch buffer is zeroed .bss, so it has no magic number.
            context.expectPanic("Can't read the device tree.")
            _ = describeMachine(
                deviceTreeAt: fixture_scratch_address(),
                MachineRequirements(console: "arm,pl011", interruptController: "arm,cortex-a15-gic", readable: 0..<UInt.max, devices: 0..<UInt.max, bootCore: 0),
            )
        }
    }
}
