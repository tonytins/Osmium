/// Usable memory in more pieces than the kernel can track stops the boot
/// with a panic, rather than quietly losing some of it.
enum Suite {
    static let name: StaticString = "FragmentedMemory"

    static func run(_ run: inout TestRun) {
        run.test("too many usable ranges panics") { context in
            // Within the first 1 GiB, which both architectures reach, and
            // away from the kernel. A hole in each MiB makes 17 ranges.
            let mebibyte: UInt = 0x10_0000
            var ram = MemoryMap()
            _ = ram.append(MemoryRange(start: 0x2000_0000, size: 16 * mebibyte))
            var reserved = ReservationList()
            for index in 0..<16 {
                _ = reserved.append(MemoryRange(start: 0x2000_0000 + UInt(index) * mebibyte + 0x1000, size: 0x1000), "a hole")
            }
            context.expectPanic("The usable memory splits into more than 16 ranges.")
            _ = findUsableMemory(BootMemory(ram: ram, reserved: reserved))
        }
    }
}
