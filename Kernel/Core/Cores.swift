/// The cores the kernel can run on, as the firmware lists them: the device
/// tree's `/cpus` on aarch64, and ACPI's MADT on x86_64. `Platform.start`
/// records them. Only the first core runs for now.
///
/// Each core has a number. 0 is the core the kernel booted on, and the
/// rest follow in the order the firmware lists them. A core finds its own
/// number in a register only the kernel uses, `TPIDR_EL1` on aarch64 and
/// the GS base on x86_64, which `Boot.S` sets on the first core before any
/// Swift runs.
enum Cores {
    /// The most cores the kernel runs on. Bridge.h's `CORE_CAPACITY` must
    /// match, which the Cores suite checks.
    static let capacity = 8

    /// Each core's hardware ID, by number: its MPIDR_EL1 affinity on
    /// aarch64, and its APIC ID on x86_64.
    nonisolated(unsafe) private static var hardwareIDs = InlineArray<8, UInt>(repeating: 0)

    /// How many cores the kernel can run on, at most `capacity`.
    nonisolated(unsafe) private(set) static var count = 1

    /// How many usable cores the firmware listed, which may be more than
    /// `capacity`.
    nonisolated(unsafe) private(set) static var listed = 1

    /// The number of the core running this.
    static var current: Int {
        Int(arch_core_number())
    }

    /// The hardware ID of core `number`.
    static func hardwareID(of number: Int) -> UInt {
        hardwareIDs[number]
    }

    /// Records the cores in `list`, whose first is the one running this.
    /// `Platform.start` calls it once.
    static func record(_ list: CoreList) {
        for index in 0..<list.count {
            hardwareIDs[index] = list[index]
        }
        count = list.count
        listed = list.listed
    }
}

/// The cores a reader found, without allocating: the core the kernel
/// booted on, which is core 0, then up to `Cores.capacity - 1` others in
/// the order they're listed. Cores past those are counted but not kept.
struct CoreList {
    /// The hardware ID of the core the kernel booted on.
    let boot: UInt
    /// Whether the boot core has been listed.
    private(set) var hasBoot = false
    private var others = InlineArray<7, UInt>(repeating: 0)
    private var otherCount = 0
    /// How many cores were listed, kept or not.
    private(set) var listed = 0

    init(boot: UInt) {
        self.boot = boot
    }

    /// How many cores are kept: the boot core and the others, or none
    /// until the boot core is listed.
    var count: Int {
        hasBoot ? 1 + otherCount : 0
    }

    /// The hardware ID of core `number`: the boot core, then the others.
    subscript(number: Int) -> UInt {
        number == 0 ? boot : others[number - 1]
    }

    /// Adds the core with hardware ID `id`. Returns false, and adds
    /// nothing, if it's already kept, which firmware never should list.
    mutating func append(_ id: UInt) -> Bool {
        if id == boot {
            guard !hasBoot else {
                return false
            }
            hasBoot = true
        } else {
            for index in 0..<otherCount where others[index] == id {
                return false
            }
            if otherCount < others.count {
                others[otherCount] = id
                otherCount += 1
            }
        }
        listed += 1
        return true
    }
}
