/// The entry point of a test kernel, in place of `Kernel/Main`. It runs one
/// suite, `Suite` from a `Kernel/Tests/<Name>/` folder, and reports on the
/// serial port in the protocol `osmium-test` reads (described in full in
/// `Sources/TestProtocol/SuiteReport.swift`):
///
///     SUITE START <suite>
///     TEST PASS <test>
///     TEST FAIL <test>: <message>
///     SUITE EXPECT PANIC <message prefix>
///     SUITE EXPECT POWER OFF
///     SUITE WAITING FOR INPUT
///     SUITE DONE <passed>/<total>
///
/// The platform starts after `SUITE START`, so a panic while reading what
/// the boot loader passed fails the suite as an unexpected panic.
@_cdecl("kmain")
func kmain(_ bootArgument: UInt) -> Never {
    Console.write("SUITE START ")
    Console.write(Suite.name)
    Console.write("\n")

    let memory = Platform.start(bootArgument: bootArgument)
    let reachable = mapMemory(memory.ram)
    pageAllocator = PageAllocator(usable: findUsableMemory(memory, reachable: reachable))
    Threads.setUp()
    Console.prepareInput()
    Platform.startInterrupts()
    Platform.startSerialInput()
    Platform.startTimer(ticksPerSecond: Clock.ticksPerSecond)
    Cores.startOthers()
    var run = TestRun(memory: memory, reachable: reachable)
    Suite.run(&run)

    Console.write("SUITE DONE ")
    Console.write(decimal: run.passed)
    Console.write("/")
    Console.write(decimal: run.passed + run.failed)
    Console.write("\n")
    Platform.exitQEMU(status: run.failed == 0 ? 0 : 1)
}

/// An interrupt a suite sends itself with `Platform.sendTestInterrupt()`,
/// standing in for a device's, so a suite can run code in an interrupt
/// handler. While `handler` is nil, the interrupt panics as unexpected.
/// A C function pointer, so calling it retains and releases nothing.
enum TestInterrupt {
    nonisolated(unsafe) static var handler: (@convention(c) () -> Void)?
}

/// Runs a suite's tests and reports each one.
struct TestRun {
    private(set) var passed: UInt = 0
    private(set) var failed: UInt = 0
    /// The memory `Platform.start` returned, for tests to check.
    let memory: BootMemory
    /// The RAM `mapMemory` made reachable.
    let reachable: MemoryMap

    /// Runs `body` as one test. Its name can't contain a colon, which ends
    /// the name in a `TEST FAIL` line.
    mutating func test(_ name: StaticString, _ body: (inout TestContext) -> Void) {
        var context = TestContext(memory: memory, reachable: reachable)
        if contains(name, UInt8(ascii: ":")) {
            context.expect(false, "test names can't contain ':'")
        } else {
            body(&context)
        }

        guard let failure = context.failure else {
            passed += 1
            Console.write("TEST PASS ")
            Console.write(name)
            Console.write("\n")
            return
        }
        failed += 1
        Console.write("TEST FAIL ")
        Console.write(name)
        Console.write(": ")
        Console.write(failure)
        if let captured = context.captured {
            Console.write(" (got \"")
            captured.write()
            Console.write("\")")
        }
        Console.write("\n")
    }

}

/// Collects a test's failures. Only the first one is reported.
struct TestContext {
    /// The memory `Platform.start` returned when the test kernel booted.
    let memory: BootMemory
    /// The RAM `mapMemory` made reachable when the test kernel booted.
    let reachable: MemoryMap
    fileprivate var failure: StaticString?
    fileprivate var captured: TextCapture?

    fileprivate init(memory: BootMemory, reachable: MemoryMap) {
        self.memory = memory
        self.reachable = reachable
    }

    /// Tells the runner that this test ends the suite in a panic whose
    /// message starts with `message`. Call it just before the code that
    /// should panic. The suite then passes only if that panic happens, so a
    /// suite can test one panic at most.
    func expectPanic(_ message: StaticString) {
        Console.write("SUITE EXPECT PANIC ")
        Console.write(message)
        Console.write("\n")
    }

    /// Tells the runner that this test ends the suite by turning the
    /// machine off, so QEMU exits with no `SUITE DONE`. Call it just
    /// before the code that powers off. The suite then passes only if
    /// QEMU exits with no panic and no `SUITE DONE`.
    func expectPowerOff() {
        Console.write("SUITE EXPECT POWER OFF\n")
    }

    /// Tells the runner the suite is ready for its input, the `input` file
    /// in the suite's folder, which it then sends to the serial port as
    /// is. Call it once per suite, and only in a suite with that file.
    func askForInput() {
        Console.write("SUITE WAITING FOR INPUT\n")
    }

    mutating func expect(_ condition: Bool, _ message: StaticString) {
        if !condition, failure == nil {
            failure = message
        }
    }

    /// Expects `capture` to hold exactly `expected`, and reports what it
    /// held if not.
    mutating func expect(_ capture: TextCapture, equals expected: StaticString, _ message: StaticString) {
        if !capture.matches(expected), failure == nil {
            failure = message
            captured = capture
        }
    }
}

/// Holds up to 32 bytes of text, such as a formatter's output, for a test
/// to compare.
struct TextCapture {
    private var bytes: InlineArray<32, UInt8> = .init(repeating: 0)
    private var count = 0
    private var overflowed = false

    mutating func append(_ byte: UInt8) {
        guard count < bytes.count else {
            overflowed = true
            return
        }
        bytes[count] = byte
        count += 1
    }

    func matches(_ expected: StaticString) -> Bool {
        guard !overflowed, expected.utf8CodeUnitCount == count else {
            return false
        }
        return expected.withUTF8Buffer { expectedBytes in
            for index in 0..<count where expectedBytes[index] != bytes[index] {
                return false
            }
            return true
        }
    }

    func write() {
        for index in 0..<count {
            Console.write(bytes[index])
        }
        if overflowed {
            Console.write("...")
        }
    }
}

private func contains(_ text: StaticString, _ byte: UInt8) -> Bool {
    text.withUTF8Buffer { bytes in
        bytes.contains(byte)
    }
}
