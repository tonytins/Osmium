import Synchronization

/// Guards what this suite's threads share, which may run on other cores
/// at the same time.
private let shared = SpinLock()

/// The timer preempts a thread whose time slice is over, so threads that
/// never yield still share the core, and what they share stays intact.
enum Suite {
    static let name: StaticString = "Preemption"

    /// Read in loops that never yield, so they must be atomics: the
    /// compiler could otherwise read a plain variable once.
    private static let stop = Atomic<Bool>(false)
    private static let firstCount = Atomic<UInt>(0)
    private static let secondCount = Atomic<UInt>(0)

    /// The free pages before the heap test, which the test after it
    /// compares, once everything the heap test allocated is freed.
    nonisolated(unsafe) private static var pagesBeforeHeapTest = 0

    static func run(_ run: inout TestRun) {
        run.test("threads that never yield share the core") { context in
            stop.store(false, ordering: .relaxed)
            let first = try? Threads.start(name: "spinner") {
                while !stop.load(ordering: .relaxed) {
                    firstCount.wrappingAdd(1, ordering: .relaxed)
                }
                return 0
            }
            let second = try? Threads.start(name: "spinner") {
                while !stop.load(ordering: .relaxed) {
                    secondCount.wrappingAdd(1, ordering: .relaxed)
                }
                return 0
            }
            guard let first, let second else {
                context.expect(false, "both threads start")
                return
            }
            Clock.sleep(milliseconds: 200)
            let firstTicks = Threads.ticksRun(of: first) ?? 0
            let secondTicks = Threads.ticksRun(of: second) ?? 0
            stop.store(true, ordering: .relaxed)
            _ = try? Threads.join(first)
            _ = try? Threads.join(second)
            context.expect(firstCount.load(ordering: .relaxed) > 0, "the first made progress")
            context.expect(secondCount.load(ordering: .relaxed) > 0, "the second made progress")
            // 20 ticks between them, one at a time in turn.
            context.expect(firstTicks >= 7 && secondTicks >= 7, "each had a fair share of the ticks")
        }

        run.test("a sleeper wakes on time while another thread spins") { context in
            stop.store(false, ordering: .relaxed)
            var late: UInt = .max
            guard let spinner = try? Threads.start(name: "spinner", {
                while !stop.load(ordering: .relaxed) {}
                return 0
            }), let sleeper = try? Threads.start(name: "sleeper", {
                let end = Clock.ticks + 5
                Threads.sleep(untilTick: end)
                late = Clock.ticks - end
                stop.store(true, ordering: .relaxed)
                return 0
            }) else {
                context.expect(false, "both threads start")
                return
            }
            _ = try? Threads.join(sleeper)
            _ = try? Threads.join(spinner)
            context.expect(late <= 1, "within a tick of its time")
        }

        run.test("registers survive preemption between threads") { context in
            // Two threads fill every register with their own patterns and
            // count down long enough for many ticks, so each is preempted
            // in the middle, and the other runs, many times.
            var survived = (first: UInt64(0), second: UInt64(0))
            let first = try? Threads.start(name: "first") {
                survived.first = registers_survive_interrupts(200_000_000)
                return 0
            }
            let second = try? Threads.start(name: "second") {
                survived.second = registers_survive_interrupts(200_000_000)
                return 0
            }
            guard let first, let second else {
                context.expect(false, "both threads start")
                return
            }
            _ = try? Threads.join(first)
            _ = try? Threads.join(second)
            context.expect((Threads.ticksRun(of: Threads.boot) ?? 0) < 5, "the boot thread waited")
            context.expect(survived.first == 1, "the first thread's survive")
            context.expect(survived.second == 1, "the second thread's survive")
        }

        pagesBeforeHeapTest = pageAllocator.freePages
        run.test("the heap stays intact when threads using it are preempted") { context in
            var intact = (UInt(0), UInt(0), UInt(0))
            var threads: [ThreadID] = []
            for index in 0..<3 {
                guard let thread = try? Threads.start(name: "allocator", {
                    let rounds = heapRounds(seed: UInt(index + 1))
                    shared.withLock {
                        switch index {
                        case 0: intact.0 = rounds
                        case 1: intact.1 = rounds
                        default: intact.2 = rounds
                        }
                    }
                    return 0
                }) else {
                    context.expect(false, "every thread starts")
                    return
                }
                threads.append(thread)
            }
            for thread in threads {
                _ = try? Threads.join(thread)
            }
            context.expect(intact.0 == heapRoundCount && intact.1 == heapRoundCount && intact.2 == heapRoundCount, "every round read back what it wrote")
        }
        run.test("the heap gives back every page once the threads are done") { context in
            context.expect(pageAllocator.freePages == pagesBeforeHeapTest, "as many free pages as before")
        }
    }

    /// How many times each thread allocates and frees in the heap test.
    private static let heapRoundCount: UInt = 600_000

    /// Allocates small arrays of sizes that vary with `seed`, checks each
    /// holds what it was made with, and frees it, `heapRoundCount` times.
    /// The arrays are small so most of the time is spent in the heap
    /// itself, where a preemption is most likely to land. Returns how many
    /// rounds read back intact.
    private static func heapRounds(seed: UInt) -> UInt {
        var intact: UInt = 0
        var size = Int(seed)
        for round in 0..<heapRoundCount {
            size = (size * 31 + 17) % 24 + 1
            let pattern = round &* seed &+ 0x5A5A
            let values = [UInt](repeating: pattern, count: size)
            if values.count == size, values[0] == pattern, values[size - 1] == pattern {
                intact += 1
            }
        }
        return intact
    }
}
