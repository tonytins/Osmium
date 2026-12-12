/// A read from an address with no memory behind it reaches the exception
/// handler and is reported as a memory fault.
enum Suite {
    static let name: StaticString = "Faults"

    static func run(_ run: inout TestRun) {
        run.test("reading a missing address panics") { context in
            #if arch(arm64)
            // Beyond the physical address range, with the MMU off.
            let address: UInt = 0xFFFF_0000_0000_0000
            context.expectPanic("Data abort")
            #else
            // Above the 1 GiB that Boot.S maps.
            let address: UInt = 0x80_0000_0000
            context.expectPanic("Page fault")
            #endif
            let value = UnsafePointer<UInt64>(bitPattern: address)!.pointee
            Console.write(hex: UInt(value))
        }
    }
}
