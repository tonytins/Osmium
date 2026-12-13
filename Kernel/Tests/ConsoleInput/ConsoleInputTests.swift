/// Guards what this suite's threads share, which may run on other cores
/// at the same time.
private let shared = SpinLock()

/// The console keeps the bytes the serial port receives for `read()`,
/// handed over in an interrupt, as the UART's handler will, by the test
/// interrupt standing in for it. Nothing here touches the UART itself.
enum Suite {
    static let name: StaticString = "ConsoleInput"

    nonisolated(unsafe) private static var nextByte = UInt8(ascii: "a")
    nonisolated(unsafe) private static var allocationsInHandler: UInt = 0

    /// What the test interrupt runs: hands the console the next letter, as
    /// a UART's handler would, and notes whether the heap allocated.
    private static let receiveInInterrupt: @convention(c) () -> Void = {
        let before = heap.allocations
        Console.received(nextByte)
        nextByte += 1
        allocationsInHandler += heap.allocations - before
    }

    static func run(_ run: inout TestRun) {
        // First, so nothing else has used the queue yet.
        run.test("the input queue is made at boot, not on first use") { context in
            let before = heap.allocations
            Console.received(UInt8(ascii: "x"))
            context.expect(heap.allocations == before, "receiving allocated nothing")
            context.expect(Console.read() == UInt8(ascii: "x"), "the byte is kept")
        }

        run.test("bytes are read in the order they arrived") { context in
            context.expect(Console.waitingInput == 0, "nothing has arrived")
            for byte in "osm".utf8 {
                Console.received(byte)
            }
            context.expect(Console.waitingInput == 3, "three bytes wait")
            let read = [Console.read(), Console.read(), Console.read()]
            context.expect(read == Array("osm".utf8), "in order")
            context.expect(Console.waitingInput == 0, "none are left")
        }

        run.test("reading blocks until the interrupt hands a byte over") { context in
            TestInterrupt.handler = receiveInInterrupt
            defer { TestInterrupt.handler = nil }
            var read: [UInt8] = []
            guard let reader = try? Threads.start(name: "reader", {
                for _ in 0..<3 {
                    let byte = Console.read()
                    shared.withLock { read.append(byte) }
                }
                return 0
            }) else {
                context.expect(false, "the reader starts")
                return
            }
            for _ in 0..<3 {
                while !isBlocked(reader) {
                    Threads.yield()
                }
                Platform.sendTestInterrupt()
                // Interrupts are on, so the handler has run by the time
                // this sleep ends.
                Clock.sleep(milliseconds: 10)
            }
            _ = try? Threads.join(reader)
            context.expect(read == Array("abc".utf8), "the reader got each byte, in order")
            context.expect(allocationsInHandler == 0, "the handler never allocated")
        }

        run.test("bytes past the capacity are dropped and counted") { context in
            let droppedBefore = Console.droppedInput
            let total = Console.inputCapacity + 3
            for index in 0..<total {
                Console.received(UInt8(truncatingIfNeeded: index))
            }
            context.expect(Console.waitingInput == Console.inputCapacity, "the queue is full")
            context.expect(Console.droppedInput - droppedBefore == 3, "the last three were dropped")
            var inOrder = true
            for index in 0..<Console.inputCapacity {
                inOrder = inOrder && Console.read() == UInt8(truncatingIfNeeded: index)
            }
            context.expect(inOrder, "the first ones kept their order")
            context.expect(Console.waitingInput == 0, "none are left")
        }
    }

    /// Whether `thread` is blocked, for any reason.
    private static func isBlocked(_ thread: ThreadID) -> Bool {
        if case .blocked = Threads.state(of: thread) {
            return true
        }
        return false
    }
}
