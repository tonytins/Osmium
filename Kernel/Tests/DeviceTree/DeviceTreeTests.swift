/// The device tree reader, on QEMU's own virt device tree and on copies of
/// it with one thing broken.
enum Suite {
    static let name: StaticString = "DeviceTree"

    static func run(_ run: inout TestRun) {
        #if arch(arm64)
        run.test("the boot's device tree gives QEMU's memory") { context in
            // arch.mk boots QEMU with -m 128M.
            context.expect(context.memory.ram.count == 1, "one memory range")
            context.expect(
                context.memory.ram[0] == MemoryRange(start: 0x4000_0000, size: 128 * 1024 * 1024),
                "128 MiB at the start of RAM",
            )
        }
        #endif

        run.test("reads the memory in QEMU's device tree") { context in
            guard let memory = try? DeviceTree(fixture()).memory() else {
                context.expect(false, "the fixture reads")
                return
            }
            context.expect(memory.count == 1, "one memory range")
            context.expect(memory[0] == MemoryRange(start: 0x4000_0000, size: 0x800_0000), "128 MiB at 0x40000000")
        }
        run.test("finds the console stdout-path names") { context in
            guard let console = try? DeviceTree(fixture()).console() else {
                context.expect(false, "the fixture reads")
                return
            }
            context.expect(console.address == 0x0900_0000, "the PL011's address")
            context.expect(console.size == 0x1000, "the PL011's register size")
            context.expect(console.isCompatible(with: "arm,pl011"), "first compatible string")
            context.expect(console.isCompatible(with: "arm,primecell"), "second compatible string")
            context.expect(!console.isCompatible(with: "arm,pl01"), "a prefix isn't a match")
            context.expect(!console.isCompatible(with: "ns16550a"), "another UART")
        }
        run.test("reads a device tree from its address") { context in
            let tree = try? DeviceTree(address: fixture_virt_dtb_address(), readable: everything)
            context.expect(tree != nil, "the fixture reads from its address")
            context.expect(error(atAddress: 0) == .missing, "address zero is no device tree")
            context.expect(error(atAddress: fixture_virt_dtb_address() + 4) == .misaligned, "unaligned address")
        }
        run.test("refuses a tree outside the memory it can read") { context in
            let start = fixture_virt_dtb_address()
            let size = UInt(fixture_virt_dtb_size())
            context.expect(error(atAddress: start, readable: 0..<start) == .outOfReach, "the tree is above it")
            context.expect(error(atAddress: start, readable: start..<start + 8) == .outOfReach, "the header runs past it")
            context.expect(
                error(atAddress: start, readable: start..<start + size - 1) == .outOfReach,
                "the last byte is past it",
            )
            context.expect(error(atAddress: start, readable: start..<start + size) == nil, "the tree just fits")
        }
        run.test("refuses a console outside device memory") { context in
            let virt = fixture_virt_dtb_address()
            // QEMU's PL011 is 4 KiB at 0x09000000.
            let requirements = { (devices: Range<UInt>) in
                MachineRequirements(console: "arm,pl011", interruptController: "arm,cortex-a15-gic", readable: everything, devices: devices, bootCore: 0)
            }
            context.expect(
                machineError(virt, requirements(0..<0x0900_0000)) == .consoleOutOfReach,
                "the console is above device memory",
            )
            context.expect(
                machineError(virt, requirements(0..<0x0900_0FFF)) == .consoleOutOfReach,
                "the console's last byte is past it",
            )
            context.expect(machineError(virt, requirements(0..<0x0900_1000)) == nil, "the console just fits")
            context.expect(
                machineError(virt, MachineRequirements(console: "ns16550a", interruptController: "arm,cortex-a15-gic", readable: everything, devices: everything, bootCore: 0))
                    == .consoleNotCompatible,
                "a UART the kernel can't drive",
            )
        }
        run.test("a range can end at the top of the address space") { context in
            // The largest end a MemoryRange can hold is UInt.max itself.
            let tree = changedFixture { bytes in
                let reg = valueOffset(node: "memory@40000000", property: "reg")!
                put64(bytes, at: reg, UInt64(UInt.max) - 0x1000)
                put64(bytes, at: reg + 8, 0x1000)
            }
            let memory = try? DeviceTree(tree).memory()
            context.expect(memory?[0].end == UInt.max, "end is UInt.max")
        }

        run.test("refuses a bad magic number") { context in
            let tree = changedFixture { put32($0, at: 0, 0xD00D_FEEE) }
            context.expect(error(reading: tree) == .badMagic, "magic number")
        }
        run.test("refuses a format newer than version 17") { context in
            // last_comp_version, at offset 24.
            let tree = changedFixture { put32($0, at: 24, 18) }
            context.expect(error(reading: tree) == .unsupportedVersion, "last compatible version 18")
        }
        run.test("refuses a format older than version 17") { context in
            // version, at offset 20.
            let tree = changedFixture { put32($0, at: 20, 16) }
            context.expect(error(reading: tree) == .unsupportedVersion, "version 16")
        }
        run.test("refuses a blob shorter than its header says") { context in
            let tree = changedFixture(dropping: 1)
            context.expect(error(reading: tree) == .truncated, "one byte short")
            let header = changedFixture(dropping: fixture().count - 39)
            context.expect(error(reading: header) == .truncated, "shorter than a header")
        }
        run.test("refuses a size over 2 MiB") { context in
            let tree = changedFixture { put32($0, at: 4, 2 * 1024 * 1024 + 1) }
            context.expect(error(reading: tree) == .tooLarge, "totalsize")
        }
        run.test("refuses a structure block past the end") { context in
            // size_dt_struct, at offset 36.
            let tree = changedFixture { put32($0, at: 36, 0x10_0000) }
            context.expect(error(reading: tree) == .malformed, "size_dt_struct")
        }
        run.test("refuses a property longer than its block") { context in
            let tree = changedFixture { bytes in
                let value = valueOffset(node: "", property: "#address-cells")!
                // The length is two words before the value.
                put32(bytes, at: value - 8, 0x10_0000)
            }
            context.expect(error(reading: tree) == .malformed, "property length")
        }
        run.test("refuses a property name outside the strings") { context in
            let tree = changedFixture { bytes in
                let value = valueOffset(node: "", property: "#address-cells")!
                put32(bytes, at: value - 4, 0x10_0000)
            }
            context.expect(error(reading: tree) == .malformed, "name offset")
        }
        run.test("refuses a root that never closes") { context in
            let tree = changedFixture { bytes in
                // The structure block ends with the root's END_NODE, then
                // END. Make the END_NODE a NOP.
                let end = structureEnd()
                put32(bytes, at: end - 8, 0x4)
            }
            context.expect(error(reading: tree) == .malformed, "unbalanced nodes")
        }
        run.test("refuses an unknown token") { context in
            let tree = changedFixture { put32($0, at: structureEnd() - 4, 0x7) }
            context.expect(error(reading: tree) == .malformed, "token 7")
        }
        run.test("refuses address cells it can't hold") { context in
            let tree = changedFixture { bytes in
                put32(bytes, at: valueOffset(node: "", property: "#address-cells")!, 3)
            }
            context.expect(error(reading: tree) == .unsupportedCells, "three address cells")
        }
        run.test("refuses a range past the address space") { context in
            let tree = changedFixture { bytes in
                let reg = valueOffset(node: "memory@40000000", property: "reg")!
                put64(bytes, at: reg, UInt64(UInt.max) - 0xFFF)
            }
            context.expect(error(reading: tree) == .rangeOverflows, "start plus size overflows")
        }
        run.test("refuses a tree with no memory") { context in
            let tree = changedFixture { bytes in
                write(bytes, at: valueOffset(node: "memory@40000000", property: "device_type")!, "memorx")
            }
            context.expect(error(reading: tree) == .noMemory, "no memory node")
        }
        run.test("refuses a console it can't find") { context in
            let alias = changedStdoutPath("serial0")
            context.expect(error(reading: alias) == .consoleIsAlias, "an alias")
            let deeper = changedStdoutPath("/bus/pl011")
            context.expect(error(reading: deeper) == .consoleNotOnRoot, "a node below the root's children")
            let missing = changedStdoutPath("/pl011@9000001")
            context.expect(error(reading: missing) == .consoleNotFound, "a node that isn't there")
            let empty = changedStdoutPath("")
            context.expect(error(reading: empty) == .consoleNotFound, "an empty path")
        }
        run.test("finds the interrupt controller the root names") { context in
            guard let controller = try? DeviceTree(fixture()).interruptController() else {
                context.expect(false, "the fixture reads")
                return
            }
            // QEMU's GICv2: the distributor, then the CPU interface.
            context.expect(controller.address == 0x0800_0000, "the distributor's address")
            context.expect(controller.size == 0x1_0000, "the distributor's register size")
            context.expect(
                controller.secondRegisters == MemoryRange(start: 0x0801_0000, size: 0x1_0000),
                "the CPU interface's registers",
            )
            context.expect(controller.isCompatible(with: "arm,cortex-a15-gic"), "a GICv2")
        }
        run.test("refuses an interrupt controller it can't find") { context in
            context.expect(
                error(interruptControllerOf: fixture(.reserved)) == .noInterruptParent,
                "a tree with no interrupt-parent",
            )
            let unknown = changedFixture { bytes in
                put32(bytes, at: valueOffset(node: "", property: "interrupt-parent")!, 0x8099)
            }
            context.expect(
                error(interruptControllerOf: unknown) == .interruptControllerNotFound,
                "a phandle no node has",
            )
            // 0x8003 is the GIC's v2m frame, a child of the GIC rather than
            // of the root.
            let deeper = changedFixture { bytes in
                put32(bytes, at: valueOffset(node: "", property: "interrupt-parent")!, 0x8003)
            }
            context.expect(
                error(interruptControllerOf: deeper) == .interruptControllerNotFound,
                "a node below the root's children",
            )
            // Give the GIC's second range a size of zero, which the reader
            // leaves out: two cells of address and two of size, so its
            // size's low cell is the last of eight.
            let oneRange = changedFixture { bytes in
                put32(bytes, at: valueOffset(node: "intc@8000000", property: "reg")! + 28, 0)
            }
            context.expect(
                error(interruptControllerOf: oneRange) == .interruptControllerHasNoAddress,
                "one register range",
            )
        }
        run.test("refuses an interrupt controller it can't drive or reach") { context in
            let virt = fixture_virt_dtb_address()
            let requirements = { (controller: StaticString, devices: Range<UInt>) in
                MachineRequirements(console: "arm,pl011", interruptController: controller, readable: everything, devices: devices, bootCore: 0)
            }
            context.expect(
                machineError(virt, requirements("arm,gic-v3", everything)) == .interruptControllerNotCompatible,
                "a GICv3",
            )
            context.expect(
                machineError(virt, requirements("arm,cortex-a15-gic", 0x0800_1000..<0x0900_1000))
                    == .interruptControllerOutOfReach,
                "the distributor starts below device memory",
            )
            context.expect(
                machineError(virt, requirements("arm,cortex-a15-gic", 0x0800_0000..<0x0900_1000)) == nil,
                "both ranges just fit",
            )
        }
        run.test("reads the console's interrupt") { context in
            let machine = try? readMachine(deviceTreeAt: fixture_virt_dtb_address(), virtRequirements)
            context.expect(
                machine?.consoleInterrupt == DeviceInterrupt(id: 33, isEdgeTriggered: false),
                "QEMU's UART: shared peripheral interrupt 1, high level",
            )
            let edge = consoleInterrupt(changedInterrupts(type: 0, number: 2, flags: 1))
            context.expect(edge == .success(DeviceInterrupt(id: 34, isEdgeTriggered: true)), "a rising edge")
            let last = consoleInterrupt(changedInterrupts(type: 0, number: 987, flags: 4))
            context.expect(last == .success(DeviceInterrupt(id: 1019, isEdgeTriggered: false)), "the last shared ID")
            let named = consoleInterrupt(fixture(.interrupts))
            context.expect(
                named == .success(DeviceInterrupt(id: 34, isEdgeTriggered: true)),
                "a console that names the root's controller itself",
            )
        }
        run.test("refuses a console interrupt it can't use") { context in
            context.expect(
                consoleInterrupt(changedInterrupts(type: 1, number: 1, flags: 4)) == .failure(.consoleInterruptUnsupported),
                "a private peripheral interrupt",
            )
            context.expect(
                consoleInterrupt(changedInterrupts(type: 0, number: 988, flags: 4)) == .failure(.consoleInterruptUnsupported),
                "past the last shared ID",
            )
            context.expect(
                consoleInterrupt(changedInterrupts(type: 0, number: 1, flags: 2)) == .failure(.consoleInterruptUnsupported),
                "a falling edge",
            )
            context.expect(
                consoleInterrupt(changedInterrupts(type: 0, number: 1, flags: 8)) == .failure(.consoleInterruptUnsupported),
                "a low level",
            )
            let twoCells = changedFixture { bytes in
                put32(bytes, at: valueOffset(node: "intc@8000000", property: "#interrupt-cells")!, 2)
            }
            context.expect(consoleInterrupt(twoCells) == .failure(.unsupportedInterruptCells), "two cells")
            context.expect(
                consoleInterrupt(changedStdoutPath("/pl011@9001000", in: .interrupts)) == .failure(.consoleHasNoInterrupt),
                "no interrupts property",
            )
            context.expect(
                consoleInterrupt(changedStdoutPath("/pl011@9002000", in: .interrupts))
                    == .failure(.consoleInterruptParentUnsupported),
                "another controller's interrupt",
            )
        }
        run.test("ignores options after the console's path") { context in
            let tree = changedFixture { bytes in
                // Make room for options: rename the UART one character
                // shorter, which pads to the same 16 bytes, and grow the
                // stdout-path value into its one byte of padding.
                write(bytes, at: nodeNameOffset("pl011@9000000")!, "pl011@900000\0")
                let value = valueOffset(node: "chosen", property: "stdout-path")!
                put32(bytes, at: value - 8, 16)
                write(bytes, at: value, "/pl011@900000:9\0")
            }
            context.expect(error(reading: tree) == nil, "the tree still reads")
            context.expect((try? DeviceTree(tree).console().address) == 0x0900_0000, "the path without its options")
        }

        run.test("reserves QEMU's device tree itself") { context in
            let reserved = try? DeviceTree(fixture()).reservations()
            guard reserved?.count == 1 else {
                context.expect(false, "only the blob: QEMU reserves nothing else")
                return
            }
            context.expect(
                reserved?[0].range == MemoryRange(start: fixture_virt_dtb_address(), size: UInt(fixture_virt_dtb_size())),
                "the blob's address and size",
            )
        }
        run.test("reads every kind of reservation") { context in
            guard let reserved = try? DeviceTree(fixture(.reserved)).reservations() else {
                context.expect(false, "the fixture reads")
                return
            }
            guard reserved.count == 3 else {
                context.expect(false, "the blob, /memreserve/, and one /reserved-memory child")
                return
            }
            context.expect(reserved[1].range == MemoryRange(start: 0x4700_0000, size: 0x1_0000), "/memreserve/")
            context.expect(reserved[2].range == MemoryRange(start: 0x47F0_0000, size: 0x10_0000), "firmware@47f00000")
        }
        run.test("refuses a broken reservation block") { context in
            // off_mem_rsvmap, at offset 16.
            let misaligned = changedFixture { put32($0, at: 16, 0x2C) }
            context.expect(error(reservationsOf: misaligned) == .malformed, "not 8-byte aligned")
            let unterminated = changedFixture { bytes in
                put32(bytes, at: 16, UInt32(fixture().count - 8) & ~7)
            }
            context.expect(error(reservationsOf: unterminated) == .malformed, "runs past the end")
            let past = changedFixture { put32($0, at: 16, UInt32(fixture().count + 8)) }
            context.expect(error(reading: past) == .malformed, "starts past the end")
        }
        run.test("refuses a reservation past the address space") { context in
            let tree = changedFixture(.reserved) { bytes in
                // The block's first entry: the /memreserve/ line.
                let block = Int(read32(fixture(.reserved), at: 16))
                put64(bytes, at: block, UInt64(UInt.max) - 0xFFF)
            }
            context.expect(error(reservationsOf: tree) == .rangeOverflows, "start plus size overflows")
        }
        run.test("refuses /reserved-memory with translated addresses") { context in
            // Give #size-cells the name of ranges, making a ranges with a
            // value, without moving anything in the blob.
            let tree = changedFixture(.reserved) { bytes in
                let ranges = valueOffset(in: .reserved, node: "reserved-memory", property: "ranges")!
                let sizeCells = valueOffset(in: .reserved, node: "reserved-memory", property: "#size-cells")!
                put32(bytes, at: sizeCells - 4, read32(fixture(.reserved), at: ranges - 4))
            }
            context.expect(error(reservationsOf: tree) == .unsupportedReservedMemory, "non-empty ranges")
        }

        run.test("reads the one core in QEMU's device tree") { context in
            let cores = try? DeviceTree(fixture()).cores(boot: 0)
            context.expect(cores?.count == 1 && cores?.listed == 1, "one core")
            context.expect(cores?[0] == 0, "MPIDR affinity 0")
        }
        run.test("reads usable cores, the boot core first") { context in
            guard let cores = try? DeviceTree(fixture(.cores)).cores(boot: 0x101) else {
                context.expect(false, "the fixture reads")
                return
            }
            context.expect(cores.listed == 9, "nine usable, leaving out the disabled one and what isn't a core")
            context.expect(cores.count == Cores.capacity, "only as many as the kernel runs on are kept")
            context.expect(cores[0] == 0x101, "the boot core is core 0")
            context.expect(cores[1] == 0x0 && cores[2] == 0x1 && cores[3] == 0x100, "then the rest in order")
            context.expect(cores[4] == 0x102 && cores[7] == 0x105, "skipping the boot core")
        }
        run.test("refuses /cpus without the boot core") { context in
            context.expect(error(coresOf: fixture(.cores), boot: 0x200) == .bootCoreNotListed, "a disabled core")
            context.expect(error(coresOf: fixture(.cores), boot: 0x7) == .bootCoreNotListed, "a core not listed")
            context.expect(error(coresOf: fixture(.reserved), boot: 0) == .noCores, "no /cpus")
        }
        run.test("refuses broken /cpus") { context in
            let duplicate = changedFixture(.cores) { bytes in
                put32(bytes, at: wordOffset(in: .cores, of: 0x106)!, 0x1)
            }
            context.expect(error(coresOf: duplicate, boot: 0) == .duplicateCore, "the same core twice")
            let threeCells = changedFixture(.cores) { bytes in
                put32(bytes, at: valueOffset(in: .cores, node: "cpus", property: "#address-cells")!, 3)
            }
            context.expect(error(coresOf: threeCells, boot: 0) == .unsupportedCoreCells, "three address cells")
            let twoCells = changedFixture(.cores) { bytes in
                put32(bytes, at: valueOffset(in: .cores, node: "cpus", property: "#address-cells")!, 2)
            }
            context.expect(error(coresOf: twoCells, boot: 0) == .malformed, "a reg shorter than its cells")
        }

        run.test("a memory map holds 16 ranges") { context in
            var map = MemoryMap()
            var accepted = 0
            for index in 0..<17 where map.append(MemoryRange(start: UInt(index) * 0x1000, size: 0x1000)) {
                accepted += 1
            }
            context.expect(accepted == MemoryMap.capacity, "16 ranges, then full")
            context.expect(map.count == 16, "count")
            context.expect(map.totalSize == 16 * 0x1000, "total size")
        }
    }

    // MARK: - Reading

    /// The error reading `bytes` as a device tree, its memory, and its
    /// console, or nil if all three read.
    private static func error(reading bytes: UnsafeRawBufferPointer) -> DeviceTreeError? {
        do throws(DeviceTreeError) {
            let tree = try DeviceTree(bytes)
            _ = try tree.memory()
            _ = try tree.console()
            return nil
        } catch {
            return error
        }
    }

    private static func error(interruptControllerOf bytes: UnsafeRawBufferPointer) -> DeviceTreeError? {
        do throws(DeviceTreeError) {
            _ = try DeviceTree(bytes).interruptController()
            return nil
        } catch {
            return error
        }
    }

    private static func error(coresOf bytes: UnsafeRawBufferPointer, boot: UInt) -> DeviceTreeError? {
        do throws(DeviceTreeError) {
            _ = try DeviceTree(bytes).cores(boot: boot)
            return nil
        } catch {
            return error
        }
    }

    private static func error(reservationsOf bytes: UnsafeRawBufferPointer) -> DeviceTreeError? {
        do throws(DeviceTreeError) {
            _ = try DeviceTree(bytes).reservations()
            return nil
        } catch {
            return error
        }
    }

    /// What QEMU's virt machine needs, with nothing out of reach.
    private static var virtRequirements: MachineRequirements {
        MachineRequirements(
            console: "arm,pl011",
            interruptController: "arm,cortex-a15-gic",
            readable: everything,
            devices: everything,
            bootCore: 0,
        )
    }

    /// The console's interrupt in the tree `bytes`, which must be in the
    /// scratch buffer or a fixture, or why it can't be read.
    private static func consoleInterrupt(_ bytes: UnsafeRawBufferPointer) -> Result<DeviceInterrupt, DeviceTreeError> {
        do throws(DeviceTreeError) {
            return .success(try readMachine(deviceTreeAt: UInt(bitPattern: bytes.baseAddress), virtRequirements).consoleInterrupt)
        } catch {
            return .failure(error)
        }
    }

    /// The virt fixture with its UART's interrupt specifier replaced.
    private static func changedInterrupts(type: UInt32, number: UInt32, flags: UInt32) -> UnsafeRawBufferPointer {
        changedFixture { bytes in
            let value = valueOffset(node: "pl011@9000000", property: "interrupts")!
            put32(bytes, at: value, type)
            put32(bytes, at: value + 4, number)
            put32(bytes, at: value + 8, flags)
        }
    }

    /// The whole address space, for tests that aren't about reach.
    private static let everything: Range<UInt> = 0..<UInt.max

    private static func error(atAddress address: UInt, readable: Range<UInt> = everything) -> DeviceTreeError? {
        do throws(DeviceTreeError) {
            _ = try DeviceTree(address: address, readable: readable)
            return nil
        } catch {
            return error
        }
    }

    private static func machineError(_ address: UInt, _ requirements: MachineRequirements) -> DeviceTreeError? {
        do throws(DeviceTreeError) {
            _ = try readMachine(deviceTreeAt: address, requirements)
            return nil
        } catch {
            return error
        }
    }

    // MARK: - The fixture

    /// The device tree fixtures, from Kernel/Testing/Fixtures.
    private enum Fixture {
        /// QEMU's virt device tree.
        case virt
        /// reserved.dts: every kind of reservation.
        case reserved
        /// interrupts.dts: UARTs whose interrupts differ.
        case interrupts
        /// cores.dts: more cores than the kernel runs on.
        case cores
    }

    private static func fixture(_ which: Fixture = .virt) -> UnsafeRawBufferPointer {
        switch which {
        case .virt:
            UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: fixture_virt_dtb_address()), count: fixture_virt_dtb_size())
        case .reserved:
            UnsafeRawBufferPointer(
                start: UnsafeRawPointer(bitPattern: fixture_reserved_dtb_address()),
                count: fixture_reserved_dtb_size(),
            )
        case .interrupts:
            UnsafeRawBufferPointer(
                start: UnsafeRawPointer(bitPattern: fixture_interrupts_dtb_address()),
                count: fixture_interrupts_dtb_size(),
            )
        case .cores:
            UnsafeRawBufferPointer(
                start: UnsafeRawPointer(bitPattern: fixture_cores_dtb_address()),
                count: fixture_cores_dtb_size(),
            )
        }
    }

    /// Copies the fixture into the scratch buffer, lets `change` edit the
    /// copy, and returns it without its last `dropping` bytes.
    private static func changedFixture(
        _ which: Fixture = .virt,
        dropping: Int = 0,
        _ change: (UnsafeMutableRawBufferPointer) -> Void = { _ in },
    ) -> UnsafeRawBufferPointer {
        let source = fixture(which)
        precondition(source.count <= fixture_scratch_size(), "the scratch buffer is too small for the fixture")
        let copy = UnsafeMutableRawBufferPointer(
            start: UnsafeMutableRawPointer(bitPattern: fixture_scratch_address()),
            count: source.count,
        )
        copy.copyMemory(from: source)
        change(copy)
        return UnsafeRawBufferPointer(rebasing: copy[0..<(source.count - dropping)])
    }

    /// The fixture with `/chosen`'s `stdout-path` replaced by `path`, which
    /// must fit in the original's 15 bytes.
    private static func changedStdoutPath(_ path: StaticString, in which: Fixture = .virt) -> UnsafeRawBufferPointer {
        changedFixture(which) { bytes in
            let value = valueOffset(in: which, node: "chosen", property: "stdout-path")!
            for index in 0..<15 {
                bytes[value + index] = 0
            }
            write(bytes, at: value, path)
        }
    }

    // Header fields, from the Devicetree Specification v0.4, section 5.2.

    private static func structureStart(_ which: Fixture = .virt) -> Int { Int(read32(fixture(which), at: 8)) }
    private static func structureEnd(_ which: Fixture = .virt) -> Int {
        structureStart(which) + Int(read32(fixture(which), at: 36))
    }

    /// Where the value of `property` is in the fixture, in `node`, a child
    /// of the root, or the root itself when `node` is empty. A small walk of
    /// its own, so the tests don't trust the reader to find what they
    /// break.
    private static func valueOffset(in which: Fixture = .virt, node: StaticString, property: StaticString) -> Int? {
        let bytes = fixture(which)
        let strings = Int(read32(bytes, at: 12))
        var offset = structureStart(which)
        var depth = -1
        var inNode = false
        while offset < structureEnd(which) {
            let token = read32(bytes, at: offset)
            offset += 4
            switch token {
            case 0x1:
                depth += 1
                var end = offset
                while bytes[end] != 0 { end += 1 }
                inNode = depth <= 1 && matches(bytes, offset..<end, node) && (depth == 0) == (node.utf8CodeUnitCount == 0)
                offset = (end + 4) & ~3
            case 0x2:
                depth -= 1
                inNode = false
            case 0x3:
                let length = Int(read32(bytes, at: offset))
                let nameStart = strings + Int(read32(bytes, at: offset + 4))
                offset += 8
                var nameEnd = nameStart
                while bytes[nameEnd] != 0 { nameEnd += 1 }
                if inNode, matches(bytes, nameStart..<nameEnd, property) {
                    return offset
                }
                offset = (offset + length + 3) & ~3
            default:
                break
            }
        }
        return nil
    }

    /// Where the only 4-byte-aligned word in the fixture's structure block
    /// that holds `value` is, such as a core's unique `reg`.
    private static func wordOffset(in which: Fixture, of value: UInt32) -> Int? {
        var found: Int?
        var offset = structureStart(which)
        while offset < structureEnd(which) {
            if read32(fixture(which), at: offset) == value {
                guard found == nil else {
                    return nil
                }
                found = offset
            }
            offset += 4
        }
        return found
    }

    /// Where a node's name is in the fixture's structure block.
    private static func nodeNameOffset(_ name: StaticString) -> Int? {
        let bytes = fixture()
        var offset = structureStart()
        while offset + 4 + name.utf8CodeUnitCount < structureEnd() {
            if read32(bytes, at: offset) == 0x1,
                matches(bytes, (offset + 4)..<(offset + 4 + name.utf8CodeUnitCount), name),
                bytes[offset + 4 + name.utf8CodeUnitCount] == 0
            {
                return offset + 4
            }
            offset += 4
        }
        return nil
    }

    private static func matches(_ bytes: UnsafeRawBufferPointer, _ range: Range<Int>, _ text: StaticString) -> Bool {
        text.withUTF8Buffer { expected in
            guard expected.count == range.count else { return false }
            for index in 0..<expected.count where bytes[range.lowerBound + index] != expected[index] {
                return false
            }
            return true
        }
    }

    // MARK: - Big-endian bytes

    private static func read32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
        UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
    }

    private static func put32(_ bytes: UnsafeMutableRawBufferPointer, at offset: Int, _ value: UInt32) {
        for index in 0..<4 {
            bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(24 - index * 8))
        }
    }

    private static func put64(_ bytes: UnsafeMutableRawBufferPointer, at offset: Int, _ value: UInt64) {
        put32(bytes, at: offset, UInt32(truncatingIfNeeded: value >> 32))
        put32(bytes, at: offset + 4, UInt32(truncatingIfNeeded: value))
    }

    private static func write(_ bytes: UnsafeMutableRawBufferPointer, at offset: Int, _ text: StaticString) {
        text.withUTF8Buffer { source in
            for index in 0..<source.count {
                bytes[offset + index] = source[index]
            }
        }
    }
}
