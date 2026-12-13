/// What a thread in the table is doing.
enum ThreadState: Equatable {
    /// The entry holds no thread.
    case free
    /// The thread can run, and is waiting for its turn.
    case ready
    /// The thread is the one running.
    case running
    /// The thread has ended, and keeps its entry until it's joined.
    case finished
}

/// A thread, as `Threads.start(name:_:)` returns it. An entry in the table
/// is reused once its thread is gone, so the ID also carries the entry's
/// generation, and an ID for a thread that's gone never names the thread
/// that took its place.
struct ThreadID: Equatable {
    /// The thread's entry in the table.
    let entry: Int
    /// How many threads the entry had held when this one started.
    let generation: UInt32
}

/// How a thread ended, as `Threads.join(_:)` returns it.
enum ThreadEnd: Equatable {
    /// Its closure returned, or it called `Threads.exit(status:)`.
    case returned(status: Int)
}

/// Why a thread operation couldn't be done.
enum ThreadError: Error, Equatable {
    /// Every entry in the table holds a thread.
    case tableFull
    /// The ID names a thread that's gone: joined, or detached and ended.
    case noSuchThread
    /// A thread can't wait for itself to end.
    case joiningItself
    /// The thread is detached, or is the boot thread, so nothing can join
    /// it.
    case notJoinable
}

/// A thread's name, up to 32 bytes of UTF-8 kept in place, so a panic can
/// write it without the heap.
struct ThreadName {
    static let capacity = 32

    private var bytes = InlineArray<32, UInt8>(repeating: 0)
    /// How many bytes of the name are kept.
    private(set) var count = 0

    init() {}

    /// Keeps as much of `name` as fits, cut before a character that
    /// doesn't fit whole.
    init(_ name: StaticString) {
        name.withUTF8Buffer { utf8 in
            var length = min(utf8.count, Self.capacity)
            // A UTF-8 continuation byte is 0b10xxxxxx. If the first byte
            // that doesn't fit is one, the character it belongs to started
            // inside the name, so back up to that character's first byte.
            if length < utf8.count {
                while length > 0, utf8[length] & 0xC0 == 0x80 {
                    length -= 1
                }
            }
            for index in 0..<length {
                bytes[index] = utf8[index]
            }
            count = length
        }
    }

    /// Whether the name is exactly `text`.
    func matches(_ text: StaticString) -> Bool {
        text.withUTF8Buffer { utf8 in
            guard utf8.count == count else {
                return false
            }
            for index in 0..<count where utf8[index] != bytes[index] {
                return false
            }
            return true
        }
    }

    /// Writes the name to the console, without allocating.
    func write() {
        for index in 0..<count {
            Console.write(bytes[index])
        }
    }
}

/// The kernel's threads, in a table of fixed size so the scheduler, which
/// runs in interrupts, never allocates. Entry 0 is the boot thread, the
/// one `kmain` runs on, using the stack `Boot.S` set up; entry `n` runs on
/// slot `n - 1` of `StackPool`. Osmium runs on one core, so one thread at
/// most is running.
///
/// Switching is cooperative for now: a thread runs until it calls
/// `yield()`, `join(_:)`, or `exit(status:)`, or its closure returns.
///
/// A thread that ends keeps its entry, with how it ended, until another
/// thread joins it. A detached thread gives its entry back as it ends.
enum Threads {
    /// The boot thread, and one thread for each stack in the pool. The
    /// Threads suite checks it matches the pool in `linker.ld` and
    /// `THREAD_TABLE_CAPACITY` in `Bridge.h`.
    static let capacity = 17

    /// The boot thread, which never needs starting and can't be joined.
    static let boot = ThreadID(entry: 0, generation: 0)

    /// One entry's thread.
    private struct Record {
        var state: ThreadState = .free
        var generation: UInt32 = 0
        var isDetached = false
        var name = ThreadName()
        /// How it ended, once `state` is `.finished`.
        var end = ThreadEnd.returned(status: 0)
    }

    // The table is in static storage rather than on the heap, so the
    // scheduler and the panic path don't depend on the heap, and starting
    // the kernel allocates nothing for it. Each thread's stack pointer is
    // kept in `thread_stack_pointers`, in C, since `arch_switch_threads`
    // writes to it and needs an address that never moves.

    nonisolated(unsafe) private static var records = InlineArray<17, Record>(repeating: Record())

    /// What each thread that hasn't started yet will run. The scheduler
    /// never touches it, so the interrupt path never retains or releases.
    nonisolated(unsafe) private static var closures = InlineArray<17, (() -> Int)?>(repeating: nil)

    /// The entry of the thread running now.
    nonisolated(unsafe) private static var currentEntry = 0

    /// Records the boot thread as the only thread, running. `kmain` calls
    /// it once, before any other thread exists.
    static func setUp() {
        records[boot.entry] = Record(state: .running, name: ThreadName("boot"))
        currentEntry = boot.entry
    }

    /// The thread running now.
    static var current: ThreadID {
        ThreadID(entry: currentEntry, generation: records[currentEntry].generation)
    }

    /// How many threads the table holds, the boot thread and finished
    /// threads not yet joined included.
    static var count: Int {
        var count = 0
        for index in 0..<capacity where records[index].state != .free {
            count += 1
        }
        return count
    }

    /// What `thread` is doing, or nil if it's gone.
    static func state(of thread: ThreadID) -> ThreadState? {
        entry(of: thread).map { records[$0].state }
    }

    /// `thread`'s name, or nil if it's gone.
    static func name(of thread: ThreadID) -> ThreadName? {
        entry(of: thread).map { records[$0].name }
    }

    /// The pool slot holding `thread`'s stack, or nil for the boot thread.
    static func stackSlot(of thread: ThreadID) -> Int? {
        thread.entry == boot.entry ? nil : thread.entry - 1
    }

    /// Starts a thread called `name` that runs `entry`, then ends with the
    /// status `entry` returns. It's ready to run at the next switch.
    static func start(name: StaticString, _ entry: @escaping () -> Int) throws(ThreadError) -> ThreadID {
        let interrupts = arch_disable_interrupts()
        defer { arch_restore_interrupts(interrupts) }
        guard let index = (1..<capacity).first(where: { records[$0].state == .free }) else {
            throw .tableFull
        }
        let generation = records[index].generation &+ 1
        records[index] = Record(state: .ready, generation: generation, name: ThreadName(name))
        closures[index] = entry
        thread_stack_pointers_address()![index] = arch_prepare_thread_stack(StackPool.top(index - 1))
        return ThreadID(entry: index, generation: generation)
    }

    /// Lets the next ready thread run, and returns when this one's turn
    /// comes again. Returns at once if no other thread is ready.
    static func yield() {
        let interrupts = arch_disable_interrupts()
        switchToNextReady()
        arch_restore_interrupts(interrupts)
    }

    /// Waits for `thread` to end, gives its entry back, and returns how it
    /// ended. For now it waits by yielding until the thread has finished.
    static func join(_ thread: ThreadID) throws(ThreadError) -> ThreadEnd {
        let interrupts = arch_disable_interrupts()
        defer { arch_restore_interrupts(interrupts) }
        guard let index = entry(of: thread) else {
            throw .noSuchThread
        }
        guard index != currentEntry else {
            throw .joiningItself
        }
        guard index != boot.entry, !records[index].isDetached else {
            throw .notJoinable
        }
        while records[index].state != .finished {
            switchToNextReady()
            // Another thread may have joined it, or detached it, while
            // this one waited.
            guard entry(of: thread) != nil else {
                throw .noSuchThread
            }
            guard !records[index].isDetached else {
                throw .notJoinable
            }
        }
        let end = records[index].end
        free(index)
        return end
    }

    /// Lets `thread` give its entry back as soon as it ends, without
    /// anything joining it. A thread that has already ended gives it back
    /// now.
    static func detach(_ thread: ThreadID) throws(ThreadError) {
        let interrupts = arch_disable_interrupts()
        defer { arch_restore_interrupts(interrupts) }
        guard let index = entry(of: thread) else {
            throw .noSuchThread
        }
        guard index != boot.entry, !records[index].isDetached else {
            throw .notJoinable
        }
        if records[index].state == .finished {
            free(index)
        } else {
            records[index].isDetached = true
        }
    }

    /// Ends the running thread with `status` and runs the next ready one.
    /// A thread ends this way when its closure returns, and can call it
    /// itself, though then nothing its callers hold is released. With no
    /// other thread ready, there's nothing to switch to, and it panics.
    static func exit(status: Int) -> Never {
        _ = arch_disable_interrupts()
        if records[currentEntry].isDetached {
            // The stack is still in use until the switch below, but with
            // interrupts off on one core, nothing can start a thread on it
            // before then.
            free(currentEntry)
        } else {
            records[currentEntry].end = .returned(status: status)
            records[currentEntry].state = .finished
        }
        switchToNextReady()
        panic("No thread is ready to run.") {
            Console.write("  the last ready thread ended\n")
        }
    }

    /// Writes "  on thread <name>" as a panic's last line, once threads
    /// are set up. It only reads static storage, so it's safe during a
    /// panic.
    static func writeCurrentForPanic() {
        guard records[currentEntry].state != .free, records[currentEntry].name.count > 0 else {
            return
        }
        Console.write("  on thread ")
        records[currentEntry].name.write()
        Console.write("\n")
    }

    /// The entry `thread` is in, or nil if it's gone.
    private static func entry(of thread: ThreadID) -> Int? {
        guard thread.entry >= 0, thread.entry < capacity,
              records[thread.entry].state != .free,
              records[thread.entry].generation == thread.generation else {
            return nil
        }
        return thread.entry
    }

    /// Gives entry `index` back. Its generation stays, so the next thread
    /// there gets a new one.
    private static func free(_ index: Int) {
        records[index] = Record(generation: records[index].generation)
    }

    /// Switches to the next ready thread after the current one, in order
    /// round the table, and returns when the current one runs again. If
    /// none is ready, it returns at once. Interrupts must be disabled.
    private static func switchToNextReady() {
        let previous = currentEntry
        var next: Int?
        for step in 1..<capacity {
            let candidate = (previous + step) % capacity
            if records[candidate].state == .ready {
                next = candidate
                break
            }
        }
        guard let next else {
            return
        }
        if records[previous].state == .running {
            records[previous].state = .ready
        }
        records[next].state = .running
        currentEntry = next
        let stackPointers = thread_stack_pointers_address()!
        arch_switch_threads(stackPointers + previous, stackPointers[next])
    }

    /// Takes the running thread's closure out of the table and runs it, so
    /// the closure is released when it returns.
    @inline(never)
    fileprivate static func runEntry() -> Int {
        let entry = closures[currentEntry]
        closures[currentEntry] = nil
        return entry?() ?? 0
    }
}

/// Where a new thread starts, on its own stack, from `thread_start` in
/// `Boot.S`. The switch into it ran with interrupts disabled, so it
/// enables them, as every thread runs with them on.
@_cdecl("thread_entry")
func threadEntry() -> Never {
    arch_enable_interrupts()
    let status = Threads.runEntry()
    Threads.exit(status: status)
}
