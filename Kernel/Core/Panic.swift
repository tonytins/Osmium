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
func panic(_ message: StaticString, details: () -> Void = {}) -> Never {
    if isPanicking {
        Platform.halt()
    }
    isPanicking = true

    Console.write("KERNEL PANIC: ")
    Console.write(message)
    Console.write("\n")
    details()
    Platform.halt()
}
