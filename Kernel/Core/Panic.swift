/// Set by the first panic. Osmium runs on one core with interrupts masked,
/// so nothing else can touch it while a panic is in progress.
nonisolated(unsafe) private var isPanicking = false

/// Stops the kernel with a message. Use it when carrying on would mean
/// running with bad state.
///
/// `details` writes any extra lines, such as the faulting address. A panic
/// that starts while another is being reported, for example because the
/// report itself faulted, halts without writing anything, so a broken
/// console can't loop forever.
///
/// In a test kernel, a panic stops QEMU with status 1 instead of halting,
/// so the test runner doesn't wait for its timeout.
func panic(_ message: StaticString, details: () -> Void = {}) -> Never {
    if isPanicking {
        Platform.halt()
    }
    isPanicking = true

    Console.write("KERNEL PANIC: ")
    Console.write(message)
    Console.write("\n")
    details()
    #if KERNEL_TESTS
    Platform.exitQEMU(status: 1)
    #else
    Platform.halt()
    #endif
}

/// Whether `address` is in the unmapped guard page under the stack or the
/// exception stack, which means a fault there came from running off the
/// end of a stack. The exception handlers use it to report a stack
/// overflow by name.
func isStackGuard(_ address: UInt) -> Bool {
    let stack = stack_guard_address()
    let exceptionStack = exception_stack_guard_address()
    return (address >= stack && address - stack < pageSize)
        || (address >= exceptionStack && address - exceptionStack < pageSize)
}
