/// The boot routes the console UART's interrupt to this core: through the
/// GIC on aarch64, as the device tree describes it, and through the I/O
/// APIC on x86_64, from COM1's ISA line. The UART raises nothing until its
/// receive interrupt is turned on, so this checks the routing as the
/// controllers hold it, and that routing refuses lines the controller
/// doesn't have.
enum Suite {
    static let name: StaticString = "InterruptRouting"

    static func run(_ run: inout TestRun) {
        #if arch(arm64)
        run.test("the console's interrupt is the one QEMU's device tree gives") { context in
            // `interrupts = <0 1 4>`: shared peripheral interrupt 1, high
            // level, which is GIC ID 33.
            context.expect(Platform.consoleInterrupt == DeviceInterrupt(id: 33, isEdgeTriggered: false), "ID 33, level")
        }

        run.test("the GIC sends it to this core, enabled") { context in
            let id = Platform.consoleInterrupt.id
            context.expect(GIC.isEnabled(id), "enabled")
            // A GIC serving one core, as QEMU's does here, reads its
            // targets as zero and sends everything to that core.
            context.expect(GIC.targetsOf(id) & ~1 == 0, "to no core but this one")
            context.expect(!GIC.isEdgeTriggered(id), "level-triggered")
        }

        run.test("routing sets an interrupt's trigger") { context in
            // ID 80, shared peripheral interrupt 48, which nothing on
            // QEMU's virt machine raises.
            context.expect(GIC.route(DeviceInterrupt(id: 80, isEdgeTriggered: true)), "routed edge-triggered")
            context.expect(GIC.isEdgeTriggered(80), "edge-triggered")
            context.expect(GIC.route(DeviceInterrupt(id: 80, isEdgeTriggered: false)), "routed level-triggered")
            context.expect(!GIC.isEdgeTriggered(80), "level-triggered")
            context.expect(GIC.targetsOf(80) & ~1 == 0, "to no core but this one")
            context.expect(!GIC.isEdgeTriggered(Platform.consoleInterrupt.id), "the console's is unchanged")
        }

        run.test("routing refuses an interrupt that isn't shared or isn't there") { context in
            context.expect(GIC.lineCount == 288, "QEMU's GIC has 288 IDs")
            context.expect(!GIC.route(DeviceInterrupt(id: 27, isEdgeTriggered: false)), "a private peripheral interrupt")
            context.expect(!GIC.route(DeviceInterrupt(id: 288, isEdgeTriggered: false)), "the first ID past the last")
            context.expect(!GIC.isEnabled(288), "left as it was")
        }
        #elseif arch(x86_64)
        run.test("an I/O APIC answers at q35's address") { context in
            context.expect(IOAPIC.isPresent, "present")
            context.expect(IOAPIC.version == 0x20, "QEMU's version")
            context.expect(IOAPIC.lineCount == 24, "24 lines")
        }

        run.test("COM1's line goes to its vector on this core") { context in
            let entry = IOAPIC.entry(IOAPIC.com1Line)
            // Vector 80, and zeros for fixed delivery, a physical
            // destination, active high, edge-triggered, and unmasked.
            context.expect(entry.low & 0x1_FFFF == UInt32(Platform.com1Vector), "vector 80, unmasked, edge, high")
            context.expect(entry.high >> 24 == Platform.localAPICIdentifier, "to this core's local APIC")
        }

        run.test("routing refuses a line the I/O APIC doesn't have") { context in
            let destination = Platform.localAPICIdentifier
            context.expect(!IOAPIC.route(24, to: 81, destination: destination), "the first line past the last")
            context.expect(IOAPIC.entry(IOAPIC.com1Line).low & 0xFF == UInt32(Platform.com1Vector), "COM1's is unchanged")
        }
        #endif
    }
}
