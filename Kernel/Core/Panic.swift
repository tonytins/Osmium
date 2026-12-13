import Synchronization

/// The number of the core that panicked, plus one, or 0 before any panic.
/// The first panic on any core sets it, and a panic on another core finds
/// it set and halts.
private let panickingCore = Atomic<UInt>(0)

/// Whether a panic has started, on any core. While it's set, the console
/// writes without its lock, which whatever panicked may hold.
var isPanicking: Bool {
    panickingCore.load(ordering: .acquiring) != 0
}

/// Whether a core other than this one has panicked, which a core waiting
/// for a spin lock checks, since the panicking core may hold it.
var isAnotherCorePanicking: Bool {
    let core = panickingCore.load(ordering: .acquiring)
    return core != 0 && core != UInt(Cores.current) + 1
}

/// Stops the kernel with a message. Use it when carrying on would mean
/// running with bad state.
///
/// It stops the other cores first, then writes the message. `details`
/// writes any extra lines, such as the faulting address, then a line names
/// the core, if more than one was running, and the last names the thread
/// that was running, once there are threads. A panic that starts while another is
/// being reported, on this core, for example because the report itself
/// faulted, or on another, halts without writing anything, so a broken
/// console can't loop forever.
///
/// In a test kernel, a panic stops QEMU with status 1 instead of halting,
/// so the test runner doesn't wait for its timeout.
func panic(_ message: StaticString, details: () -> Void = {}) -> Never {
    // No interrupt, and so no other thread, runs while the panic is
    // written. Nothing turns them back on.
    _ = arch_disable_interrupts()
    let core = Cores.current
    guard panickingCore.compareExchange(
        expected: 0, desired: UInt(core) + 1, successOrdering: .acquiringAndReleasing, failureOrdering: .relaxed,
    ).exchanged else {
        Platform.halt()
    }
    Cores.stopOthers()

    Console.write("KERNEL PANIC: ")
    Console.write(message)
    Console.write("\n")
    details()
    if Cores.runningCount > 1 {
        Console.write("  on core ")
        Console.write(decimal: UInt(core))
        Console.write("\n")
    }
    Threads.writeCurrentForPanic()
    #if KERNEL_TESTS
    Platform.exitQEMU(status: 1)
    #else
    Platform.halt()
    #endif
}
