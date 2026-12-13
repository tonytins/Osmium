/// What a thread in the table is doing.
enum ThreadState: Equatable {
    /// The entry holds no thread.
    case free
    /// The thread can run, and is waiting for its turn.
    case ready
    /// The thread is the one running.
    case running
    /// The thread is waiting, and won't run until what it waits for
    /// happens.
    case blocked(WaitReason)
    /// The thread has ended, and keeps its entry until it's joined.
    case finished
}

/// What a blocked thread is waiting for. As in Unix's sleep and wakeup, and
/// Haiku's condition variables, which are keyed by the object waited for,
/// the reason is kept in the waiting thread's own entry rather than in a
/// queue, so waking scans the table and ending a blocked thread leaves
/// nothing to tidy.
enum WaitReason: Equatable {
    /// For the thread to end, in `Threads.join(_:)`.
    case ending(ThreadID)
    /// For `Clock.ticks` to reach this count, in `Clock.sleep`.
    case time(UInt)
    /// For an item in this `BoundedQueue`, in its `take()`.
    case item(ObjectIdentifier)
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
    /// Another thread ended it with `Threads.end(_:)`.
    case ended
}

/// What `Threads.list()` gives for each thread.
struct ThreadInfo {
    let id: ThreadID
    let name: ThreadName
    let state: ThreadState
    /// How many timer ticks arrived while it was running.
    let ticks: UInt
    let isDetached: Bool
    /// The core running it, if it's running.
    let core: Int?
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
    /// A thread can't end itself with `Threads.end(_:)`; it calls
    /// `Threads.exit(status:)` instead.
    case endingItself
    /// The thread is the boot thread or an idle thread, which never end.
    case notEndable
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

    /// Calls `body` with the name's bytes.
    func withBytes<Result>(_ body: (ArraySlice<UInt8>) -> Result) -> Result {
        var copy: [UInt8] = []
        for index in 0..<count {
            copy.append(bytes[index])
        }
        return body(copy[...])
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
/// slot `n - 1` of `StackPool`. Every core runs threads from the one
/// table, as in xv6, so as many threads run at once as there are cores,
/// and a thread may run on a different core each turn.
///
/// The table is guarded by a `SpinLock`, which a thread switching away
/// holds across the switch, and the thread it switches to releases, as in
/// xv6 and Haiku: a thread is never seen half switched, and no other core
/// can pick a thread until it's off the stack it was running on.
///
/// A thread runs until it calls `yield()`, blocks in `join(_:)`,
/// `Clock.sleep`, or `BoundedQueue.take()`, ends, or its time slice runs out and the timer preempts
/// it. Which ready thread runs next, and for how long, is up to `Policy`.
/// A thread that becomes ready wakes a resting core with an interrupt.
///
/// Each core has an idle thread, entries 1 on, one for each core in
/// order, which runs only when no other thread is ready, and rests the
/// core. A thread can be pinned to a core, and then runs only there: each
/// idle thread is pinned to its own core, and the boot thread to the
/// first, where `kmain` set up the timer and the devices' interrupts.
///
/// A thread ends when its closure returns, when it calls `exit(status:)`,
/// or when another thread ends it with `end(_:)`. It keeps its entry,
/// with how it ended, until another thread joins it. A detached thread
/// gives its entry back as it ends.
enum Threads {
    /// The boot thread, and one thread for each stack in the pool. The
    /// Threads suite checks it matches the pool in `linker.ld` and
    /// `THREAD_TABLE_CAPACITY` in `Bridge.h`.
    static let capacity = 33

    /// The boot thread, which never needs starting and can't be joined.
    static let boot = ThreadID(entry: 0, generation: 0)

    /// The first core's idle thread, which `setUp()` starts, and which
    /// never ends and can't be joined.
    static var idle: ThreadID {
        idle(ofCore: 0)
    }

    /// Core `core`'s idle thread, which `setUp()` starts.
    static func idle(ofCore core: Int) -> ThreadID {
        ThreadID(entry: idleEntry(ofCore: core), generation: 1)
    }

    /// How many idle threads `setUp()` started, one for each core.
    nonisolated(unsafe) private static var idleCount = 0

    /// Decides which ready thread runs next, and for how long.
    typealias Policy = RoundRobin

    /// One entry's thread.
    private struct Record {
        var state: ThreadState = .free
        var generation: UInt32 = 0
        var isDetached = false
        var name = ThreadName()
        /// How many timer ticks arrived while it was running.
        var ticks: UInt = 0
        /// How many more ticks it may run before another ready thread
        /// gets a turn, from `Policy.timeSlice(for:)`.
        var ticksLeft: UInt = 0
        /// How it ended, once `state` is `.finished`.
        var end = ThreadEnd.returned(status: 0)
        /// Set by `end(_:)` while the thread runs on another core, which
        /// ends it at its next interrupt.
        var isEnding = false
        /// The only core the thread runs on, or nil if it runs on any.
        var pinnedCore: Int? = nil
    }

    /// Held while reading or changing the table, and across a switch.
    /// Taken after a `BoundedQueue`'s lock when both are needed, and
    /// before `memoryLock`.
    private static let lock = SpinLock()

    // The table is in static storage rather than on the heap, so the
    // scheduler and the panic path don't depend on the heap, and starting
    // the kernel allocates nothing for it. Each thread's stack pointer is
    // kept in `thread_stack_pointers`, in C, since `arch_switch_threads`
    // writes to it and needs an address that never moves.

    nonisolated(unsafe) private static var records = InlineArray<33, Record>(repeating: Record())

    /// What each thread that hasn't started yet will run. The scheduler
    /// never touches it, so the interrupt path never retains or releases.
    nonisolated(unsafe) private static var closures = InlineArray<33, (() -> Int)?>(repeating: nil)

    /// The entry of the thread each core is running, by core number, or
    /// -1 for a core that isn't running threads yet. A thread reads its
    /// own core's holding the lock, with interrupts disabled, since it may
    /// be on another core after any switch.
    nonisolated(unsafe) private static var currentEntries = InlineArray<8, Int>(repeating: -1)

    /// Whether the tick each core is handling should end its running
    /// thread's turn, which `preemptIfDue()` does.
    nonisolated(unsafe) private static var turnIsOver = InlineArray<8, Bool>(repeating: false)

    /// The entry of the thread running on this core. The lock must be held.
    private static var currentEntry: Int {
        get { currentEntries[Cores.current] }
        set { currentEntries[Cores.current] = newValue }
    }

    /// Records the boot thread, running on this core, and starts an idle
    /// thread for each core. `kmain` calls it once, after `Platform.start`
    /// records the cores, before any other thread exists.
    static func setUp() {
        records[boot.entry] = Record(state: .running, name: ThreadName("boot"), pinnedCore: Cores.current)
        currentEntries[Cores.current] = boot.entry
        // An idle thread runs `idleLoop` rather than a closure, since
        // storing a closure in the table allocates, and an idle thread
        // shouldn't need the heap.
        for core in 0..<Cores.count {
            guard let thread = try? start(name: "idle", pinnedCore: core, nil), thread == idle(ofCore: core) else {
                panic("Can't start an idle thread.")
            }
            idleCount += 1
        }
    }

    /// Starts running threads on this core, a core after the first, with
    /// its idle thread, which takes the next ready thread. `core_main`
    /// calls it once, with interrupts disabled, and the idle thread turns
    /// them on.
    static func runOnThisCore() -> Never {
        lock.acquire()
        let entry = idleEntry(ofCore: Cores.current)
        records[entry].state = .running
        currentEntry = entry
        // Nothing switches back to the stack this leaves, so where its
        // stack pointer is saved doesn't matter.
        var abandoned: UInt = 0
        arch_switch_threads(&abandoned, thread_stack_pointers_address()![entry])
        panic("A core went back to the stack it started on.")
    }

    /// The thread running now.
    static var current: ThreadID {
        lock.withLock {
            ThreadID(entry: currentEntry, generation: records[currentEntry].generation)
        }
    }

    /// The core running `thread`, or nil if it isn't running.
    static func core(running thread: ThreadID) -> Int? {
        lock.withLock {
            entry(of: thread).flatMap { core(runningEntry: $0) }
        }
    }

    /// How many threads the table holds, the boot thread, the idle
    /// thread, and finished threads not yet joined included.
    static var count: Int {
        lock.withLock {
            var count = 0
            for index in 0..<capacity where records[index].state != .free {
                count += 1
            }
            return count
        }
    }

    /// What `thread` is doing, or nil if it's gone.
    static func state(of thread: ThreadID) -> ThreadState? {
        lock.withLock {
            entry(of: thread).map { records[$0].state }
        }
    }

    /// `thread`'s name, or nil if it's gone.
    static func name(of thread: ThreadID) -> ThreadName? {
        lock.withLock {
            entry(of: thread).map { records[$0].name }
        }
    }

    /// How many timer ticks arrived while `thread` was running, a measure
    /// of the processor time it has had, or nil if it's gone. The idle
    /// thread's count is the time the core rested.
    static func ticksRun(of thread: ThreadID) -> UInt? {
        lock.withLock {
            entry(of: thread).map { records[$0].ticks }
        }
    }

    /// Every thread in the table, in order of entry, as they were at one
    /// moment. The table is copied holding its lock, and the list built
    /// from the copy after, so the scheduler isn't held up while it
    /// allocates.
    static func list() -> [ThreadInfo] {
        let (copy, cores) = lock.withLock { (records, currentEntries) }
        var threads: [ThreadInfo] = []
        for index in 0..<capacity where copy[index].state != .free {
            let record = copy[index]
            threads.append(ThreadInfo(
                id: ThreadID(entry: index, generation: record.generation),
                name: record.name,
                state: record.state,
                ticks: record.ticks,
                isDetached: record.isDetached,
                core: record.state == .running ? (0..<Cores.capacity).first { cores[$0] == index } : nil,
            ))
        }
        return threads
    }

    /// The pool slot holding `thread`'s stack, or nil for the boot thread.
    static func stackSlot(of thread: ThreadID) -> Int? {
        thread.entry == boot.entry ? nil : thread.entry - 1
    }

    /// Starts a thread called `name` that runs `entry`, then ends with the
    /// status `entry` returns. It's ready to run at once, on any core, or
    /// only on core `core`, which must be running, if one is given.
    static func start(name: StaticString, onCore core: Int? = nil, _ entry: @escaping () -> Int) throws(ThreadError) -> ThreadID {
        if let core {
            guard core >= 0, core < Cores.count, Cores.isRunning(core) else {
                panic("A thread was pinned to a core that isn't running.") {
                    Console.write("  core ")
                    Console.write(decimal: UInt(bitPattern: core))
                    Console.write("\n")
                }
            }
        }
        return try start(name: name, pinnedCore: core, Optional(entry))
    }

    /// Starts a thread, which runs `entry`, or `idleLoop` if it's nil.
    private static func start(name: StaticString, pinnedCore: Int? = nil, _ entry: (() -> Int)?) throws(ThreadError) -> ThreadID {
        try lock.withLock { () throws(ThreadError) -> ThreadID in
            guard let index = (1..<capacity).first(where: { records[$0].state == .free }) else {
                throw .tableFull
            }
            let generation = records[index].generation &+ 1
            records[index] = Record(state: .ready, generation: generation, name: ThreadName(name), pinnedCore: pinnedCore)
            closures[index] = entry
            thread_stack_pointers_address()![index] = arch_prepare_thread_stack(StackPool.top(index - 1))
            // Idle threads are started before any other core runs threads.
            if entry != nil {
                wakeRestingCores()
            }
            return ThreadID(entry: index, generation: generation)
        }
    }

    /// Lets the next ready thread run, and returns when this one's turn
    /// comes again. Returns at once if no other thread is ready.
    static func yield() {
        lock.withLock {
            switchToNextReady()
        }
    }

    /// Blocks the running thread until `Clock.ticks` reaches `end`. Returns
    /// at once if it already has. `Clock.sleep` calls it.
    static func sleep(untilTick end: UInt) {
        lock.withLock {
            // Checked holding the lock, which the tick needs to wake
            // anything, so the tick that ends the sleep can't land between
            // the check and blocking.
            if Clock.ticks < end {
                block(.time(end))
            }
        }
    }

    /// Wakes every thread whose sleep ends at or before `now`.
    /// `Clock.tick()` calls it, on the first core, in the timer's
    /// interrupt.
    static func wakeSleepers(now: UInt) {
        lock.withLock {
            var woke = false
            for index in 0..<capacity {
                if case .blocked(.time(let end)) = records[index].state, end <= now {
                    records[index].state = .ready
                    woke = true
                }
            }
            if woke {
                wakeRestingCores()
            }
        }
    }

    /// Counts a tick against the thread running on this core, and decides
    /// whether its turn is over: its time slice has run out, or it's the
    /// idle thread and another is ready. Every core's timer interrupt calls
    /// it, after `Clock.tick()` on the first, and the handler calls
    /// `preemptIfDue()` once it's done.
    static func tick() {
        lock.withLock {
            let core = Cores.current
            let entry = currentEntries[core]
            guard entry >= 0 else {
                return
            }
            records[entry].ticks &+= 1
            if isIdleEntry(entry) {
                turnIsOver[core] = (0..<capacity).contains { isRunnable($0, onCore: core) }
            } else if records[entry].ticksLeft > 1 {
                records[entry].ticksLeft -= 1
            } else {
                turnIsOver[core] = true
            }
        }
    }

    /// Switches to the next ready thread if the tick just handled ended
    /// the running thread's turn, and returns when this thread runs
    /// again, and ends the running thread if `end(_:)` asked to from
    /// another core. Each architecture's interrupt handler calls it last,
    /// after acknowledging the timer's or the wake interrupt, with
    /// interrupts masked.
    static func preemptIfDue() {
        let isEnding = lock.withLock {
            let core = Cores.current
            let entry = currentEntries[core]
            guard entry >= 0 else {
                return false
            }
            if records[entry].isEnding {
                return true
            }
            guard turnIsOver[core] else {
                return false
            }
            turnIsOver[core] = false
            switchToNextReady()
            return false
        }
        if isEnding {
            finish(.ended)
        }
    }

    /// Waits for `thread` to end, gives its entry back, and returns how it
    /// ended. The running thread blocks until then.
    static func join(_ thread: ThreadID) throws(ThreadError) -> ThreadEnd {
        try lock.withLock { () throws(ThreadError) -> ThreadEnd in
            guard let index = entry(of: thread) else {
                throw .noSuchThread
            }
            guard index != currentEntry else {
                throw .joiningItself
            }
            guard isJoinable(index) else {
                throw .notJoinable
            }
            while records[index].state != .finished {
                block(.ending(thread))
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
    }

    /// Lets `thread` give its entry back as soon as it ends, without
    /// anything joining it. A thread that has already ended gives it back
    /// now.
    static func detach(_ thread: ThreadID) throws(ThreadError) {
        try lock.withLock { () throws(ThreadError) in
            guard let index = entry(of: thread) else {
                throw .noSuchThread
            }
            guard isJoinable(index) else {
                throw .notJoinable
            }
            if records[index].state == .finished {
                free(index)
            } else {
                records[index].isDetached = true
                // Anything joining it can't any more, and must be told.
                wake(.ending(thread))
            }
        }
    }

    /// Ends the running thread with `status` and runs the next ready one.
    /// A thread ends this way when its closure returns, and can call it
    /// itself, though then nothing its callers hold is released. If no
    /// other thread could ever run again, only the idle threads, it panics.
    static func exit(status: Int) -> Never {
        finish(.returned(status: status))
    }

    /// Ends the running thread, recording `end`, and runs the next ready
    /// one.
    private static func finish(_ end: ThreadEnd) -> Never {
        _ = arch_disable_interrupts()
        // Held through the switch below, and released by the thread
        // switched to. Nothing switches back here.
        lock.acquire()
        let current = currentEntry
        guard (0..<capacity).contains(where: { $0 != current && !isIdleEntry($0) && canRunAgain(records[$0].state) }) else {
            panic("No thread is left to run.") {
                Console.write("  the last thread that could run ended\n")
            }
        }
        wake(.ending(ThreadID(entry: current, generation: records[current].generation)))
        if records[current].isDetached {
            // The stack is still in use until the switch below, but this
            // core holds the lock until it's off it, and starting a thread
            // takes the lock, so nothing can start one on it before then.
            free(current)
        } else {
            records[current].end = end
            records[current].state = .finished
            records[current].isEnding = false
        }
        switchToNextReady()
        panic("An ended thread ran again.")
    }

    /// Ends `thread`, wherever it is: ready, blocked in a sleep, a join,
    /// or a queue, which it's taken off, or running on another core, which
    /// ends it at its next interrupt while the caller waits. Anything
    /// joining it is woken, and gets `ThreadEnd.ended`; a detached thread
    /// gives its entry back. It returns once the thread has ended. Ending
    /// a thread that has already ended does nothing.
    ///
    /// The thread never runs again, so nothing it holds is released: what
    /// it allocated is leaked, and a change it was making to shared state
    /// outside a lock is left half done. A thread that hasn't started yet
    /// has its closure released.
    static func end(_ thread: ThreadID) throws(ThreadError) {
        try lock.withLock { () throws(ThreadError) in
            guard let index = entry(of: thread) else {
                throw .noSuchThread
            }
            guard index != boot.entry, !isIdleEntry(index) else {
                throw .notEndable
            }
            guard index != currentEntry else {
                throw .endingItself
            }
            // Gone once ended, if it's detached.
            while entry(of: thread) != nil, records[index].state != .finished {
                if let core = core(runningEntry: index) {
                    // It ends itself at its next interrupt, or this ends it
                    // once it switches away, which wakes this either way.
                    records[index].isEnding = true
                    Platform.wakeCore(core)
                    block(.ending(thread))
                    continue
                }
                // Not running, so its stack isn't in use, and its saved
                // registers are never switched back to.
                closures[index] = nil
                wake(.ending(thread))
                if records[index].isDetached {
                    free(index)
                } else {
                    records[index].end = .ended
                    records[index].state = .finished
                    records[index].isEnding = false
                }
            }
        }
    }

    /// Writes "  on thread <name>" as a panic's last line, once threads
    /// are set up. It only reads static storage, so it's safe during a
    /// panic.
    static func writeCurrentForPanic() {
        let entry = currentEntry
        guard entry >= 0, records[entry].state != .free, records[entry].name.count > 0 else {
            return
        }
        Console.write("  on thread ")
        records[entry].name.write()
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

    /// Whether the thread in `index` may be joined or detached: not the
    /// boot thread or an idle thread, which never end, and not a thread
    /// already detached.
    private static func isJoinable(_ index: Int) -> Bool {
        index != boot.entry && !isIdleEntry(index) && !records[index].isDetached
    }

    /// The entry of core `core`'s idle thread.
    private static func idleEntry(ofCore core: Int) -> Int {
        1 + core
    }

    /// Whether entry `index` holds an idle thread.
    private static func isIdleEntry(_ index: Int) -> Bool {
        index >= 1 && index <= idleCount
    }

    /// Whether core `core` may take the thread in `index` in its turn:
    /// it's ready, not an idle thread, which a core falls back to rather
    /// than picks, and not pinned to another core.
    private static func isRunnable(_ index: Int, onCore core: Int) -> Bool {
        records[index].state == .ready && !isIdleEntry(index)
            && (records[index].pinnedCore == nil || records[index].pinnedCore == core)
    }

    /// The core running the thread in `index`, or nil if none is. The
    /// table's lock must be held.
    private static func core(runningEntry index: Int) -> Int? {
        guard records[index].state == .running else {
            return nil
        }
        return (0..<Cores.capacity).first { currentEntries[$0] == index }
    }

    /// Sends the wake interrupt to every other core resting in its idle
    /// thread, so one takes a thread that has just become ready. The
    /// table's lock must be held.
    private static func wakeRestingCores() {
        let this = Cores.current
        for core in 0..<idleCount where core != this && currentEntries[core] == idleEntry(ofCore: core) {
            Platform.wakeCore(core)
        }
    }

    /// Whether a thread in `state` is ready or running, or blocked and so
    /// may run when it's woken.
    private static func canRunAgain(_ state: ThreadState) -> Bool {
        switch state {
        case .ready, .running, .blocked: true
        case .free, .finished: false
        }
    }

    /// Blocks the running thread for `reason`, and runs another until
    /// something wakes it. The table's lock must be held from checking
    /// whether to block to here, so the wakeup can't be missed. The woken
    /// thread checks again, since another may have got there first. Never
    /// call it in an interrupt handler, or on an idle thread.
    private static func block(_ reason: WaitReason) {
        records[currentEntry].state = .blocked(reason)
        switchToNextReady()
    }

    /// Blocks the running thread for `reason`, as Unix's sleep and xv6's
    /// `sleep(chan, lk)` do, letting go of `other`, which guards what the
    /// thread waits for, and the caller holds, only once it's marked as
    /// waiting. Whatever wakes it holds `other` to change that state, so
    /// the wakeup can't be missed. Returns holding `other` again. Never
    /// call it in an interrupt handler, or on an idle thread.
    static func block(_ reason: WaitReason, releasing other: borrowing SpinLock) {
        lock.acquire()
        other.release()
        block(reason)
        lock.release()
        other.acquire()
    }

    /// Makes every thread blocked for `reason` ready. Safe in an interrupt
    /// handler.
    static func wakeAll(_ reason: WaitReason) {
        lock.withLock {
            wake(reason)
        }
    }

    /// Makes every thread blocked for `reason` ready. The table's lock must
    /// be held.
    private static func wake(_ reason: WaitReason) {
        var woke = false
        for index in 0..<capacity where records[index].state == .blocked(reason) {
            records[index].state = .ready
            woke = true
        }
        if woke {
            wakeRestingCores()
        }
    }

    /// Gives entry `index` back. Its generation stays, so the next thread
    /// there gets a new one.
    private static func free(_ index: Int) {
        records[index] = Record(generation: records[index].generation)
    }

    /// Switches to the ready thread `Policy` picks, and returns when the
    /// current one runs again, perhaps on another core. If none is ready, a
    /// thread that's still running carries on, and one that has blocked or
    /// ended gives way to this core's idle thread. The table's lock must be
    /// held, and the thread switched to releases it.
    private static func switchToNextReady() {
        let core = Cores.current
        let previous = currentEntries[core]
        let idleEntry = idleEntry(ofCore: core)
        let picked = Policy.next(after: previous, capacity: capacity) { candidate in
            isRunnable(candidate, onCore: core)
        }
        let canCarryOn = records[previous].state == .running
        guard let next = picked ?? (canCarryOn || previous == idleEntry ? nil : idleEntry) else {
            // It carries on, with a new turn.
            records[previous].ticksLeft = Policy.timeSlice(for: ThreadID(entry: previous, generation: records[previous].generation))
            return
        }
        records[next].ticksLeft = Policy.timeSlice(for: ThreadID(entry: next, generation: records[next].generation))
        if records[previous].state == .running {
            records[previous].state = .ready
        }
        if records[previous].isEnding {
            // `end(_:)` is waiting for it to stop running, to end it.
            wake(.ending(ThreadID(entry: previous, generation: records[previous].generation)))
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
        // Taken holding the lock, since the thread may move to another
        // core between reading its core's number and using it.
        let entry = lock.withLock {
            closures[currentEntry].take()
        }
        guard let entry else {
            idleLoop()
        }
        return entry()
    }

    /// What an idle thread runs: let any ready thread run, and when none
    /// is, rest the core until an interrupt, such as the wake interrupt
    /// another core sends when a thread becomes ready. It waits with interrupts
    /// still disabled, so an interrupt that wakes a thread after the check
    /// still ends the wait, and the thread runs at once.
    private static func idleLoop() -> Never {
        while true {
            withInterruptsDisabled {
                lock.withLock {
                    switchToNextReady()
                }
                arch_idle_wait()
            }
        }
    }

    /// Releases the table's lock, which the switch into a thread that
    /// hasn't run yet held. `thread_entry` calls it first.
    fileprivate static func finishFirstSwitch() {
        lock.release()
    }
}

/// Where a new thread starts, on its own stack, from `thread_start` in
/// `Boot.S`. The switch into it ran holding the table's lock, with
/// interrupts disabled, so it releases the lock and enables them, as
/// every thread runs with them on.
@_cdecl("thread_entry")
func threadEntry() -> Never {
    Threads.finishFirstSwitch()
    arch_enable_interrupts()
    let status = Threads.runEntry()
    Threads.exit(status: status)
}
