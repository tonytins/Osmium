/// Called from Boot.S for every exception, on the exception stack. Nothing
/// is recoverable yet, so each one panics.
///
/// - Parameters:
///   - vector: The vector table entry, 0 to 15. `vector % 4` is the type:
///     synchronous, IRQ, FIQ, or SError (Arm ARM D1.10.2).
///   - syndrome: ESR_EL1, which says what happened.
///   - address: ELR_EL1, the instruction that was running.
///   - faultAddress: FAR_EL1, the data address for aborts.
@_cdecl("arch_exception")
func handleException(vector: UInt, syndrome: UInt, address: UInt, faultAddress: UInt) -> Never {
    // ESR_EL1.EC, bits 31:26 (Arm ARM D24.2.40).
    let exceptionClass = (syndrome >> 26) & 0x3F
    // A data abort in a stack's guard page is a stack overflow. FAR_EL1 is
    // only valid when ISS.FnV (bit 10) is clear.
    let isDataAbort = vector % 4 == 0 && (exceptionClass == 0x24 || exceptionClass == 0x25)
    let overflowed = isDataAbort && syndrome & (1 << 10) == 0
        ? GuardedStack(guardPageHolding: faultAddress) : nil
    let message: StaticString = switch vector % 4 {
    case 1: "Unexpected IRQ"
    case 2: "Unexpected FIQ"
    case 3: "SError (asynchronous abort)"
    default: overflowed != nil ? "Stack overflow." : describe(exceptionClass: exceptionClass, syndrome: syndrome)
    }

    panic(message) {
        Console.write("  at ")
        Console.write(hex: address)
        Console.write("\n  ESR_EL1 ")
        Console.write(hex: syndrome)
        if hasFaultAddress(exceptionClass) {
            Console.write("  FAR_EL1 ")
            Console.write(hex: faultAddress)
        }
        Console.write("\n")
        overflowed?.writeOverflow()
    }
}

private func describe(exceptionClass: UInt, syndrome: UInt) -> StaticString {
    switch exceptionClass {
    case 0x00: "Undefined instruction"
    case 0x07: "FP or SIMD access trapped"
    case 0x15: "Unexpected system call (svc)"
    case 0x20, 0x21: "Instruction abort"
    case 0x22: "Misaligned program counter"
    case 0x24, 0x25: "Data abort"
    case 0x26: "Misaligned stack pointer"
    case 0x2C: "Floating-point exception"
    // Swift traps with brk #1; the immediate is in ISS bits 15:0.
    case 0x3C where syndrome & 0xFFFF == 1:
        "Swift runtime trap: a precondition, overflow, or bounds check failed"
    case 0x3C: "Breakpoint instruction (brk)"
    default: "Unexpected synchronous exception"
    }
}

/// FAR_EL1 is only meaningful for aborts and alignment faults.
private func hasFaultAddress(_ exceptionClass: UInt) -> Bool {
    switch exceptionClass {
    case 0x20, 0x21, 0x22, 0x24, 0x25: true
    default: false
    }
}
