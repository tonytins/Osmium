/// Bytes sent to the serial port reach `Console.read()`, through the
/// UART's receive interrupt: the PL011's on aarch64, and COM1's through
/// the I/O APIC on x86_64. `osmium-test` sends the `input` file beside
/// this one once the suite asks: a line to read, then a line of 299
/// letters and its newline, more than the console's 256-byte queue holds.
enum Suite {
    static let name: StaticString = "SerialInput"

    /// The input's second line: `a` to `z` over and over, 299 letters.
    private static func letter(_ index: Int) -> UInt8 {
        UInt8(ascii: "a") + UInt8(index % 26)
    }

    static func run(_ run: inout TestRun) {
        run.test("a line sent to the serial port is read back") { context in
            context.askForInput()
            var line = TextCapture()
            while true {
                let byte = Console.read()
                if byte == UInt8(ascii: "\n") {
                    break
                }
                line.append(byte)
            }
            context.expect(line, equals: "hello, osmium", "the first line")
        }

        run.test("input past the queue's room is dropped and counted, the rest kept") { context in
            // The first line's 14 bytes were read, so of the other 300,
            // 256 fit and 44 are dropped, however the reads and arrivals
            // interleaved. Wait for them all to arrive.
            let start = Clock.ticks
            while Console.waitingInput + Int(Console.droppedInput) < 300, Clock.ticks - start < 500 {
                Clock.sleep(milliseconds: 10)
            }
            context.expect(Console.waitingInput == Console.inputCapacity, "the queue is full")
            context.expect(Console.droppedInput == 44, "the last 44 bytes were dropped")
            var inOrder = true
            for index in 0..<Console.inputCapacity {
                inOrder = inOrder && Console.read() == letter(index)
            }
            context.expect(inOrder, "the first 256 letters, in order")
            context.expect(Console.waitingInput == 0, "nothing else arrived")
        }

        run.test("receiving allocates nothing") { context in
            // Every byte above went through the UART's interrupt handler.
            // Nothing has allocated since, so the count still stands.
            let before = heap.allocations
            Console.received(UInt8(ascii: "z"))
            context.expect(heap.allocations == before, "a byte is kept without the heap")
            context.expect(Console.read() == UInt8(ascii: "z"), "and read back")
        }
    }
}
