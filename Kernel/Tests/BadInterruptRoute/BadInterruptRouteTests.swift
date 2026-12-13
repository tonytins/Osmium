/// Routing a device interrupt the controller doesn't have stops the kernel
/// with a panic that says which, rather than leaving the device silent.
enum Suite {
    static let name: StaticString = "BadInterruptRoute"

    static func run(_ run: inout TestRun) {
        run.test("routing an interrupt the controller doesn't have panics") { context in
            context.expectPanic("Can't route a device's interrupt.")
            #if arch(arm64)
            Platform.routeDeviceInterrupt(DeviceInterrupt(id: 1000, isEdgeTriggered: false))
            #elseif arch(x86_64)
            Platform.routeDeviceInterrupt(line: 30, to: 81)
            #endif
        }
    }
}
