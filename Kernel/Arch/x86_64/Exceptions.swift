/// Called from Boot.S for every CPU exception (vectors 0 to 31), on the
/// exception stack. Nothing is recoverable yet, so each one panics.
///
/// - Parameters:
///   - vector: The exception number (Intel SDM Vol. 3A, table 6-1).
///   - errorCode: The error code the CPU pushed, or 0 for vectors without one.
///   - address: RIP from the exception frame.
///   - faultAddress: CR2, the address a page fault tried to reach.
@_cdecl("arch_exception")
func handleException(vector: UInt, errorCode: UInt, address: UInt, faultAddress: UInt) -> Never {
    // The non-maskable interrupt `Platform.stopOtherCores()` sends.
    if vector == 2, Cores.isStopping {
        Platform.halt()
    }
    // A page fault in a stack's guard page is a stack overflow.
    let overflowed = vector == 14 ? GuardedStack(guardPageHolding: faultAddress) : nil
    let message: StaticString = switch vector {
    case 0: "Divide error"
    case 1: "Debug exception"
    case 2: "Non-maskable interrupt"
    case 3: "Breakpoint (int3)"
    case 4: "Overflow (into)"
    case 5: "Bound range exceeded"
    case 6 where isSwiftTrap(at: address):
        "Swift runtime trap: a precondition, overflow, or bounds check failed"
    case 6: "Invalid opcode"
    case 7: "Device not available"
    case 8: "Double fault"
    case 10: "Invalid TSS"
    case 11: "Segment not present"
    case 12: "Stack-segment fault"
    case 13: "General protection fault"
    case 14 where overflowed != nil: "Stack overflow."
    case 14: "Page fault"
    case 16: "x87 floating-point error"
    case 17: "Alignment check"
    case 18: "Machine check"
    case 19: "SIMD floating-point exception"
    case 20: "Virtualization exception"
    case 21: "Control protection exception"
    default: "Unexpected exception"
    }

    panic(message) {
        Console.write("  at ")
        Console.write(hex: address)
        Console.write("\n  vector ")
        Console.write(decimal: vector)
        Console.write("  error code ")
        Console.write(hex: errorCode)
        if vector == 14 {
            Console.write("  CR2 ")
            Console.write(hex: faultAddress)
        }
        Console.write("\n")
        overflowed?.writeOverflow()
    }
}

/// Swift traps with ud2 (0F 0B). Only read the bytes when the address is
/// inside the kernel image, so a jump to a bad address can't fault again.
private func isSwiftTrap(at address: UInt) -> Bool {
    guard address >= kernel_image_start(), address < kernel_image_end() - 1,
          let instruction = UnsafePointer<UInt8>(bitPattern: address) else {
        return false
    }
    return instruction[0] == 0x0F && instruction[1] == 0x0B
}
