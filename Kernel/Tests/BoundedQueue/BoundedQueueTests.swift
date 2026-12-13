/// Guards what this suite's threads share, which may run on other cores
/// at the same time.
private let shared = SpinLock()

/// A bounded queue hands items over in order, refuses them when full, and
/// blocks a thread that takes from it until an item arrives, from another
/// thread or from an interrupt handler, which adds without allocating.
enum Suite {
    static let name: StaticString = "BoundedQueue"

    /// The queue the test interrupt adds to. Made before any interrupt, so
    /// the handler never runs its initializer.
    nonisolated(unsafe) private static let fromInterrupt = BoundedQueue<4, UInt>()
    nonisolated(unsafe) private static var nextFromInterrupt: UInt = 0
    nonisolated(unsafe) private static var addedFromInterrupt = false
    nonisolated(unsafe) private static var allocationsInHandler: UInt = 0

    /// What the test interrupt runs: adds the next number to
    /// `fromInterrupt`, and notes whether the heap allocated meanwhile.
    private static let addInInterrupt: @convention(c) () -> Void = {
        let before = heap.allocations
        nextFromInterrupt += 1
        addedFromInterrupt = Suite.fromInterrupt.add(nextFromInterrupt)
        allocationsInHandler += heap.allocations - before
    }

    static func run(_ run: inout TestRun) {
        run.test("items come out in the order they went in") { context in
            let queue = BoundedQueue<4, Int>()
            context.expect(queue.count == 0, "it starts empty")
            context.expect(queue.add(1) && queue.add(2) && queue.add(3), "each item is added")
            context.expect(queue.count == 3, "three are waiting")
            let taken = [queue.take(), queue.take(), queue.take()]
            context.expect(taken == [1, 2, 3], "first in, first out")
            context.expect(queue.count == 0, "it's empty again")
        }

        run.test("a full queue refuses an item and keeps what it holds") { context in
            let queue = BoundedQueue<2, Int>()
            context.expect(queue.add(1) && queue.add(2), "it fills")
            context.expect(!queue.add(3), "a third is refused")
            context.expect(queue.count == 2, "it still holds two")
            context.expect(queue.take() == 1 && queue.take() == 2, "the first two, in order")
        }

        run.test("items keep their order as the ring wraps round") { context in
            let queue = BoundedQueue<3, Int>()
            var inOrder = true
            var next = 0
            for item in 0..<10 {
                if !queue.add(item) {
                    inOrder = false
                }
                if item % 2 == 1 {
                    for _ in 0..<2 {
                        inOrder = inOrder && queue.take() == next
                        next += 1
                    }
                }
            }
            context.expect(inOrder, "each item came out in turn")
            context.expect(queue.count == 0, "nothing was left")
        }

        run.test("a queue with no room is always full") { context in
            let queue = BoundedQueue<0, Int>()
            context.expect(!queue.add(1), "the item is refused")
            context.expect(queue.count == 0, "it holds nothing")
        }

        run.test("taking blocks until another thread adds an item") { context in
            let queue = BoundedQueue<4, Int>()
            var taken = 0
            guard let taker = try? Threads.start(name: "taker", {
                taken = queue.take()
                return 0
            }) else {
                context.expect(false, "the taker starts")
                return
            }
            let reason = WaitReason.item(ObjectIdentifier(queue))
            while Threads.state(of: taker) != .blocked(reason) {
                Threads.yield()
            }
            let ticksBefore = Threads.ticksRun(of: taker) ?? 0
            Clock.sleep(milliseconds: 50)
            let ticksWaiting = (Threads.ticksRun(of: taker) ?? 0) - ticksBefore
            context.expect(Threads.state(of: taker) == .blocked(reason), "it's still waiting")
            context.expect(ticksWaiting == 0, "without running")
            context.expect(queue.add(7), "the item is added")
            _ = try? Threads.join(taker)
            context.expect(taken == 7, "the taker got it")
        }

        run.test("the heap counts what it allocates") { context in
            // So that the next test's count of none means something.
            let before = heap.allocations
            let array = [UInt](repeating: 1, count: Int(Clock.ticks % 8) + 64)
            context.expect(heap.allocations > before, "an array's storage is counted")
            context.expect(array.count >= 64, "the array is used")
        }

        run.test("an interrupt handler adds to the queue without allocating") { context in
            TestInterrupt.handler = addInInterrupt
            defer { TestInterrupt.handler = nil }
            var taken: [UInt] = []
            guard let taker = try? Threads.start(name: "taker", {
                for _ in 0..<3 {
                    let item = Suite.fromInterrupt.take()
                    shared.withLock { taken.append(item) }
                }
                return 0
            }) else {
                context.expect(false, "the taker starts")
                return
            }
            var allAdded = true
            for _ in 0..<3 {
                let reason = WaitReason.item(ObjectIdentifier(fromInterrupt))
                while Threads.state(of: taker) != .blocked(reason) {
                    Threads.yield()
                }
                Platform.sendTestInterrupt()
                // Interrupts are on, so the handler has run by the time
                // this sleep ends.
                Clock.sleep(milliseconds: 10)
                allAdded = allAdded && addedFromInterrupt
            }
            _ = try? Threads.join(taker)
            context.expect(allAdded, "the handler added each item")
            context.expect(taken == [1, 2, 3], "the taker woke for each, in order")
            context.expect(allocationsInHandler == 0, "the handler never allocated")
        }

        run.test("every taker gets one item, and the rest wait again") { context in
            let queue = BoundedQueue<8, Int>()
            var taken: [Int] = []
            var takers: [ThreadID] = []
            for _ in 0..<3 {
                guard let taker = try? Threads.start(name: "taker", {
                    let item = queue.take()
                    shared.withLock { taken.append(item) }
                    return 0
                }) else {
                    context.expect(false, "every taker starts")
                    return
                }
                takers.append(taker)
            }
            let reason = WaitReason.item(ObjectIdentifier(queue))
            while !takers.allSatisfy({ Threads.state(of: $0) == .blocked(reason) }) {
                Threads.yield()
            }
            // One item at a time: each wakes every taker, and the ones that
            // find it gone must wait again rather than take nothing.
            for item in 1...3 {
                _ = queue.add(item)
                while shared.withLock({ taken.count }) < item {
                    Threads.yield()
                }
                let waiting = takers.filter { Threads.state(of: $0) == .blocked(reason) }.count
                if waiting != 3 - item {
                    context.expect(false, "the others went back to waiting")
                }
            }
            for taker in takers {
                _ = try? Threads.join(taker)
            }
            context.expect(taken.sorted() == [1, 2, 3], "each item went to one taker")
            context.expect(queue.count == 0, "nothing was left")
        }
    }
}
