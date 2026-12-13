import Synchronization

/// The cores the kernel can run on, as the firmware lists them: the device
/// tree's `/cpus` on aarch64, and ACPI's MADT on x86_64. `Platform.start`
/// records them, and `startOthers()` starts every one after the first,
/// which then only counts its timer's ticks. Threads run on the first.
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

    /// Each core's hardware ID, by number, its MPIDR_EL1 affinity on
    /// aarch64 and its APIC ID on x86_64, is in `core_hardware_ids`, in
    /// Runtime/Cores.c, where x86_64's Boot.S looks up a starting core's
    /// number. Entries past `count` hold `noCore`.
    private static let noCore = UInt.max

    /// A bit for each running core, by number.
    private static let runningCores = Atomic<UInt>(1)

    /// Set by `stopOthers()`, before the cores are told to stop.
    private static let stopping = Atomic<Bool>(false)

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
        UInt(core_hardware_ids_address()![number])
    }

    /// Records the cores in `list`, whose first is the one running this.
    /// `Platform.start` calls it once.
    static func record(_ list: CoreList) {
        let ids = core_hardware_ids_address()!
        for index in 0..<capacity {
            ids[index] = UInt64(index < list.count ? list[index] : noCore)
        }
        count = list.count
        listed = list.listed
    }

    /// Whether core `number` is running.
    static func isRunning(_ number: Int) -> Bool {
        runningCores.load(ordering: .acquiring) & (1 << UInt(number)) != 0
    }

    /// How many cores are running.
    static var runningCount: Int {
        runningCores.load(ordering: .acquiring).nonzeroBitCount
    }

    /// The timer ticks core `number` has counted. Each core counts its
    /// own, in `arch_interrupt`.
    static func ticks(of number: Int) -> UInt {
        UInt(core_tick_count(UInt64(number)))
    }

    /// How long `startOthers()` waits for each core: a second.
    private static let startTicks = Clock.ticksPerSecond

    /// Starts every core after the first, one at a time, waiting up to a
    /// second for each to say it's running, and writes a line for each
    /// that doesn't. The calling thread sleeps while it waits. Call it
    /// once, on the first core, from a thread, after the timer starts.
    static func startOthers() {
        for number in 1..<count {
            let asked = Platform.startCore(number)
            let deadline = Clock.ticks + startTicks
            while asked, !isRunning(number), Clock.ticks < deadline {
                Clock.sleep(milliseconds: Clock.millisecondsPerTick)
            }
            if !isRunning(number) {
                Console.write("Core ")
                Console.write(decimal: UInt(number))
                Console.write(" didn't start.\n  hardware ID ")
                Console.write(hex: hardwareID(of: number))
                Console.write("\n")
                if !asked {
                    Console.write("  the firmware refused to start it\n")
                }
            }
        }
    }

    /// Tells every other running core to stop, for good, and returns
    /// without waiting for them. `panic` calls it, so it mustn't allocate
    /// or take a lock.
    static func stopOthers() {
        stopping.store(true, ordering: .releasing)
        if runningCores.load(ordering: .acquiring) & ~(1 << UInt(current)) != 0 {
            Platform.stopOtherCores()
        }
    }

    /// Whether `stopOthers()` has been called. A core told to stop checks
    /// it, where the platform can't tell a stop from something else.
    static var isStopping: Bool {
        stopping.load(ordering: .acquiring)
    }

    /// Where a core after the first goes once the platform has its MMU,
    /// stack, and exception handlers set up: Boot.S calls it with the
    /// number `startOthers()` gave it. It starts this core's interrupts
    /// and timer, says it's running, and waits for interrupts, for good.
    fileprivate static func run(_ number: Int) -> Never {
        Platform.startCoreInterrupts()
        Platform.startCoreTimer()
        runningCores.bitwiseOr(1 << UInt(number), ordering: .releasing)
        arch_enable_interrupts()
        while true {
            Platform.waitForInterrupt()
        }
    }
}

@_cdecl("core_main")
func coreMain(_ number: UInt) -> Never {
    Cores.run(Int(number))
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
