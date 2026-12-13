/// Set by the first panic. Only the first core runs, and a panic disables
/// interrupts first, so nothing else can touch it while a panic is in
/// progress. While it's set, the console writes without its lock, which
/// whatever panicked may hold.
nonisolated(unsafe) private(set) var isPanicking = false

/// Stops the kernel with a message. Use it when carrying on would mean
/// running with bad state.
///
/// `details` writes any extra lines, such as the faulting address, and the
/// last line names the thread that was running, once there are threads. A panic
/// that starts while another is being reported, for example because the
/// report itself faulted, halts without writing anything, so a broken
/// console can't loop forever.
///
/// In a test kernel, a panic stops QEMU with status 1 instead of halting,
/// so the test runner doesn't wait for its timeout.
func panic(_ message: StaticString, details: () -> Void = {}) -> Never {
    // No interrupt, and so no other thread, runs while the panic is
    // written. Nothing turns them back on.
    _ = arch_disable_interrupts()
    if isPanicking {
        Platform.halt()
    }
    isPanicking = true

    Console.write("KERNEL PANIC: ")
    Console.write(message)
    Console.write("\n")
    details()
    Threads.writeCurrentForPanic()
    #if KERNEL_TESTS
    Platform.exitQEMU(status: 1)
    #else
    Platform.halt()
    #endif
}
