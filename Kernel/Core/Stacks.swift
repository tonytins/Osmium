/// The pool of thread stacks in `linker.ld`: `THREAD_STACK_COUNT` slots of
/// `THREAD_STACK_SLOT` bytes, each a 4 KiB guard page that `Boot.S` leaves
/// unmapped, then the stack above it. Every thread but the boot thread
/// runs on one.
enum StackPool {
    /// How many stacks the pool holds.
    static var count: Int {
        Int((thread_stacks_end_address() - thread_stacks_start_address()) / slotSize)
    }

    /// The size of one slot, its guard page included.
    static var slotSize: UInt {
        thread_stack_slot_size()
    }

    /// The unmapped guard page at the bottom of `slot`.
    static func guardPage(_ slot: Int) -> UInt {
        thread_stacks_start_address() + UInt(slot) * slotSize
    }

    /// The top of `slot`'s stack, where its stack pointer starts. Stacks
    /// grow down, toward the guard page.
    static func top(_ slot: Int) -> UInt {
        guardPage(slot) + slotSize
    }
}

/// A stack with a guard page under it, named so a stack overflow can say
/// which stack ran out.
enum GuardedStack: Equatable {
    /// The stack `Boot.S` sets up, which the boot thread runs on.
    case boot
    /// The stack exception handlers run on.
    case exception
    /// A stack from the thread stack pool.
    case thread(slot: Int)
    /// The stack a core after the first starts on.
    case core(Int)
    /// The stack a core after the first handles exceptions on.
    case coreException(Int)

    /// The stack whose guard page holds `address`, or nil if it isn't in a
    /// guard page. The exception handlers use it to report a fault there
    /// as a stack overflow. It only compares addresses, so it's safe
    /// during a panic.
    init?(guardPageHolding address: UInt) {
        if Self.isInPage(address, stack_guard_address()) {
            self = .boot
            return
        }
        if Self.isInPage(address, exception_stack_guard_address()) {
            self = .exception
            return
        }
        if let stack = Self.coreStack(guardPageHolding: address) {
            self = stack
            return
        }
        let start = thread_stacks_start_address()
        let end = thread_stacks_end_address()
        guard address >= start, address < end else {
            return nil
        }
        let slot = (address - start) / StackPool.slotSize
        guard Self.isInPage(address, StackPool.guardPage(Int(slot))) else {
            return nil
        }
        self = .thread(slot: Int(slot))
    }

    /// Writes "  overflowed <stack>" as a panic's detail line.
    func writeOverflow() {
        Console.write("  overflowed ")
        switch self {
        case .boot:
            Console.write("the boot stack")
        case .exception:
            Console.write("the exception stack")
        case .thread(let slot):
            Console.write("thread stack ")
            Console.write(decimal: UInt(slot))
        case .core(let number):
            Console.write("core ")
            Console.write(decimal: UInt(number))
            Console.write("'s stack")
        case .coreException(let number):
            Console.write("core ")
            Console.write(decimal: UInt(number))
            Console.write("'s exception stack")
        }
        Console.write("\n")
    }

    /// The core stack whose guard page holds `address`. Core n's slot is
    /// the (n - 1)th, a guard page at its start and another under its
    /// exception stack, at its end (linker.ld).
    private static func coreStack(guardPageHolding address: UInt) -> GuardedStack? {
        let start = core_stacks_start_address()
        guard address >= start, address < core_stacks_end_address() else {
            return nil
        }
        let slotSize = core_stack_slot_size()
        let slot = (address - start) / slotSize
        let slotStart = start + slot * slotSize
        if isInPage(address, slotStart) {
            return .core(Int(slot) + 1)
        }
        if isInPage(address, slotStart + slotSize - core_exception_stack_size() - pageSize) {
            return .coreException(Int(slot) + 1)
        }
        return nil
    }

    private static func isInPage(_ address: UInt, _ page: UInt) -> Bool {
        address >= page && address - page < pageSize
    }
}
