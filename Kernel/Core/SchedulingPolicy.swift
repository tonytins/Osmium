/// Decides which ready thread runs next, and for how long, apart from the
/// mechanism in `Threads` that switches, blocks, and wakes threads. Haiku
/// splits its scheduler the same way, into modes over one mechanism.
///
/// `Threads.Policy` picks the policy when the kernel is built, as `ARCH`
/// picks an architecture, so there's no runtime dispatch. The policy runs
/// in the scheduler, sometimes in an interrupt, so it mustn't allocate.
protocol SchedulingPolicy {
    /// The policy's name, for anything that reports it.
    static var name: StaticString { get }

    /// The entry of the thread to run after the one in `current`, out of
    /// the `capacity` entries in the table, among those `isReady` accepts,
    /// or nil if none is. The idle thread is never offered.
    static func next(after current: Int, capacity: Int, isReady: (Int) -> Bool) -> Int?

    /// How many timer ticks `thread` runs before another ready thread gets
    /// its turn.
    static func timeSlice(for thread: ThreadID) -> UInt
}

/// Every ready thread in turn, in order round the table, one tick each.
enum RoundRobin: SchedulingPolicy {
    static let name: StaticString = "round robin"

    static func next(after current: Int, capacity: Int, isReady: (Int) -> Bool) -> Int? {
        for step in 1...capacity {
            let candidate = (current + step) % capacity
            if isReady(candidate) {
                return candidate
            }
        }
        return nil
    }

    static func timeSlice(for thread: ThreadID) -> UInt {
        1
    }
}
