/// What a thread in the table is doing.
enum ThreadState: Equatable {
    /// The entry holds no thread.
    case free
    /// The thread can run, and is waiting for its turn.
    case ready
    /// The thread is the one running.
    case running
    /// The thread has ended, and its entry and stack aren't free yet.
    case finished
}

/// One thread's entry in the table.
struct ThreadRecord {
    var state: ThreadState = .free
    /// The pool slot holding its stack, or nil for the boot thread, which
    /// runs on the stack `Boot.S` set up.
    var stackSlot: Int?
}

/// The kernel's threads, in a table of fixed size so the scheduler, which
/// runs in interrupts, never allocates. Entry 0 is the boot thread, the
/// one `kmain` runs on; every other thread gets a stack from `StackPool`.
/// Osmium runs on one core, so the table has one running thread at most.
enum Threads {
    /// The boot thread, and one thread for each stack in the pool. The
    /// Threads suite checks the pool in `linker.ld` matches.
    static let capacity = 17

    /// The boot thread's entry.
    static let bootThread = 0

    nonisolated(unsafe) private(set) static var table = InlineArray<17, ThreadRecord>(repeating: ThreadRecord())

    /// The entry of the thread running now.
    nonisolated(unsafe) private(set) static var current = bootThread

    /// Records the boot thread as running. `kmain` calls it once, before
    /// any other thread exists.
    static func start() {
        table[bootThread] = ThreadRecord(state: .running, stackSlot: nil)
        current = bootThread
    }
}
