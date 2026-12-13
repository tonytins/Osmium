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

/// The kernel's threads, in a table of fixed size so the scheduler, which
/// runs in interrupts, never allocates. Entry 0 is the boot thread, the
/// one `kmain` runs on, using the stack `Boot.S` set up; entry `n` runs on
/// slot `n - 1` of `StackPool`. Osmium runs on one core, so one thread at
/// most is running.
///
/// Switching is cooperative for now: a thread runs until it calls
/// `yield()` or returns.
enum Threads {
    /// The boot thread, and one thread for each stack in the pool. The
    /// Threads suite checks it matches the pool in `linker.ld` and
    /// `THREAD_TABLE_CAPACITY` in `Bridge.h`.
    static let capacity = 17

    /// The boot thread's entry.
    static let bootThread = 0

    // The table is in static storage rather than on the heap, so the
    // scheduler and the panic path don't depend on the heap, and starting
    // the kernel allocates nothing for it. Each thread's stack pointer is
    // kept in `thread_stack_pointers`, in C, since `arch_switch_threads`
    // writes to it and needs an address that never moves.

    /// Each entry's state.
    nonisolated(unsafe) private static var states = InlineArray<17, ThreadState>(repeating: .free)

    /// What each thread that hasn't started yet will run. The scheduler
    /// never touches it, so the interrupt path never retains or releases.
    nonisolated(unsafe) private static var entries = InlineArray<17, (() -> Void)?>(repeating: nil)

    /// The entry of the thread running now.
    nonisolated(unsafe) private(set) static var current = bootThread

    /// Records the boot thread as the only thread, running. `kmain` calls
    /// it once, before any other thread exists.
    static func setUp() {
        states[bootThread] = .running
        current = bootThread
    }

    /// What entry `thread` is doing.
    static func state(of thread: Int) -> ThreadState {
        states[thread]
    }

    /// The pool slot holding `thread`'s stack, or nil for the boot thread.
    static func stackSlot(of thread: Int) -> Int? {
        thread == bootThread ? nil : thread - 1
    }

    /// Starts a thread that runs `entry`, then ends. It's ready to run at
    /// the next `yield()`. Returns its entry in the table, or nil if every
    /// entry is taken.
    static func start(_ entry: @escaping () -> Void) -> Int? {
        let interrupts = arch_disable_interrupts()
        defer { arch_restore_interrupts(interrupts) }
        guard let thread = (1..<capacity).first(where: { states[$0] == .free }) else {
            return nil
        }
        entries[thread] = entry
        thread_stack_pointers_address()![thread] = arch_prepare_thread_stack(StackPool.top(thread - 1))
        states[thread] = .ready
        return thread
    }

    /// Lets the next ready thread run, and returns when this one's turn
    /// comes again. Returns at once if no other thread is ready.
    static func yield() {
        let interrupts = arch_disable_interrupts()
        switchToNextReady()
        arch_restore_interrupts(interrupts)
    }

    /// Ends the running thread and runs the next ready one. A thread ends
    /// this way when its entry returns. The boot thread mustn't call it:
    /// with no other thread ready, there's nothing to switch to.
    static func exit() -> Never {
        _ = arch_disable_interrupts()
        states[current] = .finished
        switchToNextReady()
        panic("No thread is ready to run.") {
            Console.write("  the last ready thread ended\n")
        }
    }

    /// Switches to the next ready thread after the current one, in order
    /// round the table, and returns when the current one runs again. If
    /// none is ready, it returns at once. Interrupts must be disabled.
    private static func switchToNextReady() {
        let previous = current
        var next: Int?
        for step in 1..<capacity {
            let candidate = (previous + step) % capacity
            if states[candidate] == .ready {
                next = candidate
                break
            }
        }
        guard let next else {
            return
        }
        if states[previous] == .running {
            states[previous] = .ready
        }
        states[next] = .running
        current = next
        let stackPointers = thread_stack_pointers_address()!
        arch_switch_threads(stackPointers + previous, stackPointers[next])
    }

    /// Takes the running thread's entry out of the table and runs it, so
    /// the closure is released when it returns.
    @inline(never)
    fileprivate static func runEntry() {
        let entry = entries[current]
        entries[current] = nil
        entry?()
    }
}

/// Where a new thread starts, on its own stack, from `thread_start` in
/// `Boot.S`. The switch into it ran with interrupts disabled, so it
/// enables them, as every thread runs with them on.
@_cdecl("thread_entry")
func threadEntry() -> Never {
    arch_enable_interrupts()
    Threads.runEntry()
    Threads.exit()
}
