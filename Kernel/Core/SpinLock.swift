import Synchronization

/// A lock that a core waits for by spinning, for state shared between
/// cores and between threads and interrupt handlers: the thread table, the
/// heap, the console, and each `BoundedQueue`.
///
/// A core holds it with interrupts disabled, as xv6's and Haiku's spin
/// locks require, so an interrupt handler on the same core can't wait
/// forever for a lock the code it interrupted holds. `withLock(_:)`
/// disables them; `acquire()` checks they already are. As in Haiku, a
/// misuse panics rather than deadlocking quietly: taking a lock with
/// interrupts on, taking one this core already holds, releasing one it
/// doesn't, and waiting so long the holder must be stuck.
///
/// The lock belongs to the core, not the thread: a thread may switch away
/// while holding one, and the thread switched to releases it, as the
/// thread table's lock is held across a switch.
struct SpinLock: ~Copyable {
    /// 0 when free, otherwise the holding core's number plus one.
    private let holder = Atomic<UInt>(0)

    /// How many times a core checks a held lock before deciding its holder
    /// is stuck: Haiku's `SPINLOCK_DEADLOCK_COUNT`. Locks are held for a
    /// few hundred instructions at most, so this is far beyond any real
    /// wait. It's a count rather than a time, so how long it takes varies:
    /// under QEMU's emulation, about 2 seconds on aarch64 and 20 on
    /// x86_64, whose spin hint is slow to emulate.
    static let spinLimit: UInt = 100_000_000

    init() {}

    /// Runs `body` holding the lock, with interrupts disabled, then
    /// releases it and puts interrupts back as they were.
    func withLock<Result, Failure: Error>(_ body: () throws(Failure) -> Result) throws(Failure) -> Result {
        let interrupts = arch_disable_interrupts()
        acquire()
        defer {
            release()
            arch_restore_interrupts(interrupts)
        }
        return try body()
    }

    /// Takes the lock, spinning until it's free. Interrupts must be
    /// disabled, and stay disabled until `release()`.
    func acquire() {
        guard !arch_interrupts_enabled() else {
            panic("A spin lock was taken with interrupts on.")
        }
        let mine = UInt(Cores.current) + 1
        guard holder.load(ordering: .relaxed) != mine else {
            panic("A core took a spin lock it already holds.")
        }
        var spins: UInt = 0
        while !holder.compareExchange(expected: 0, desired: mine, successOrdering: .acquiring, failureOrdering: .relaxed).exchanged {
            // The panicking core may hold the lock, and has told this one
            // to stop, which it can't hear with interrupts disabled.
            if isAnotherCorePanicking {
                Platform.halt()
            }
            spins += 1
            guard spins < Self.spinLimit else {
                panic("A spin lock was held too long.") {
                    Console.write("  held by core ")
                    Console.write(decimal: holder.load(ordering: .relaxed) &- 1)
                    Console.write("\n")
                }
            }
            arch_spin_hint()
        }
    }

    /// Releases the lock, which this core must hold.
    func release() {
        guard holder.load(ordering: .relaxed) == UInt(Cores.current) + 1 else {
            panic("A core released a spin lock it doesn't hold.")
        }
        holder.store(0, ordering: .releasing)
    }

    /// Whether this core holds the lock.
    var isHeldHere: Bool {
        holder.load(ordering: .relaxed) == UInt(Cores.current) + 1
    }

    #if KERNEL_TESTS
    /// Marks the lock as held by `core`, which can't release it, for the
    /// SpinLockTimeout suite.
    func pretendHeld(byCore core: Int) {
        holder.store(UInt(core) + 1, ordering: .releasing)
    }
    #endif
}
