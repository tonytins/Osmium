/// Swift's own types in the kernel, on the kernel's heap: what the heap is
/// for. Each test checks that every page it used came back, so a leak, or
/// a block freed into the wrong page, fails it.
enum Suite {
    static let name: StaticString = "SwiftTypes"

    static func run(_ run: inout TestRun) {
        run.test("classes are allocated and freed") { context in
            let before = pageAllocator.freePages
            Counter.deinitialized = 0
            do {
                let a = Counter(1)
                var b: Counter? = Counter(2)
                let c = a
                b = nil
                context.expect(b == nil, "b let go")
                context.expect(Counter.deinitialized == 1, "b's instance freed when its last reference went")
                context.expect(c.value == 1, "a shared reference")
            }
            context.expect(Counter.deinitialized == 2, "a's instance freed at the end of the scope")
            context.expect(pageAllocator.freePages == before, "every page back")
        }
        run.test("arrays grow and shrink") { context in
            let before = pageAllocator.freePages
            do {
                var numbers: [Int] = []
                for index in 0..<10_000 {
                    numbers.append(index)
                }
                context.expect(numbers.count == 10_000, "10,000 elements")
                context.expect(numbers.reduce(0, +) == 49_995_000, "their sum")
                numbers.removeLast(9_000)
                context.expect(numbers.last == 999, "after removing")
                let counters = (0..<100).map { Counter($0) }
                context.expect(counters[42].value == 42, "an array of classes")
            }
            context.expect(pageAllocator.freePages == before, "every page back")
        }
        run.test("strings build, compare, and count characters") { context in
            let before = pageAllocator.freePages
            do {
                var text = "Osmium"
                text += " "
                text += String(42)
                context.expect(text == "Osmium 42", "built with +=")
                let accented = "café"
                context.expect(accented.count == 4, "four characters")
                context.expect(accented.utf8.count == 5, "five UTF-8 bytes")
                context.expect("cafe\u{301}" == accented, "equal after normalizing")
                context.expect(accented.uppercased() == "CAFÉ", "uppercased")
                let count = 3
                context.expect("\(count) pages" == "3 pages", "interpolation")
                context.expect(text.split(separator: " ").count == 2, "split")
            }
            context.expect(pageAllocator.freePages == before, "every page back")
        }
        run.test("dictionaries and sets hash") { context in
            let before = pageAllocator.freePages
            do {
                var squares: [Int: Int] = [:]
                for value in 0..<1_000 {
                    squares[value] = value * value
                }
                context.expect(squares.count == 1_000, "1,000 entries")
                context.expect(squares[999] == 998_001, "a lookup")
                context.expect(squares[1_000] == nil, "a missing key")
                let names: Set<String> = ["aarch64", "x86_64", "aarch64"]
                context.expect(names.count == 2, "a set keeps one of each")
                context.expect(names.contains("x86_64"), "and finds it")
            }
            context.expect(pageAllocator.freePages == before, "every page back")
        }
    }
}

private final class Counter {
    nonisolated(unsafe) static var deinitialized = 0
    let value: Int

    init(_ value: Int) {
        self.value = value
    }

    deinit {
        Counter.deinitialized += 1
    }
}
