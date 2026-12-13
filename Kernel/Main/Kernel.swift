/// The kernel's entry point. Each architecture's Boot.S calls it once, on
/// the first core, with a stack set up, `.bss` zeroed, and the address of
/// what the boot loader passed: a device tree on aarch64, PVH's start_info
/// on x86_64.
@_cdecl("kmain")
func kmain(_ bootArgument: UInt) -> Never {
    Console.write("Osmium ")
    Console.write(Version.text)
    Console.write(" booting on ")
    Console.write(Platform.architecture)
    Console.write(" (")
    Console.write(Platform.machine)
    Console.write(")\n")

    let memory = Platform.start(bootArgument: bootArgument)

    Console.write("Cores ")
    Console.write(decimal: UInt(Cores.count))
    if Cores.listed > Cores.count {
        Console.write(" of ")
        Console.write(decimal: UInt(Cores.listed))
        Console.write(" listed")
    }
    Console.write(", booted on hardware ID ")
    Console.write(decimal: Cores.hardwareID(of: 0))
    Console.write("\n")

    let start = kernel_image_start()
    let end = kernel_image_end()
    Console.write("Kernel image ")
    Console.write(hex: start)
    Console.write(" to ")
    Console.write(hex: end)
    Console.write(" (")
    Console.write(decimal: (end - start + 1023) / 1024)
    Console.write(" KiB)\n")

    for index in 0..<memory.ram.count {
        writeRange("Memory ", memory.ram[index])
        Console.write("\n")
    }
    for index in 0..<memory.reserved.count {
        let reservation = memory.reserved[index]
        writeRange("Reserved ", reservation.range)
        Console.write(": ")
        Console.write(reservation.reason)
        Console.write("\n")
    }

    let reachable = mapMemory(memory.ram)
    let unreachable = memory.ram.totalSize - reachable.totalSize
    if unreachable > 0 {
        Console.write("Unmapped ")
        writeSize(unreachable)
        Console.write(" of RAM, in partial 2 MiB pages or past the page tables' limit\n")
    }

    let usable = findUsableMemory(memory, reachable: reachable)
    for index in 0..<usable.count {
        writeRange("Usable ", usable[index])
        Console.write("\n")
    }

    pageAllocator = PageAllocator(usable: usable)
    Console.write("Pages ")
    Console.write(decimal: UInt(pageAllocator.freePages))
    Console.write(" free (")
    writeSize(UInt(pageAllocator.freePages) * pageSize)
    Console.write("), ")
    Console.write(decimal: UInt(pageAllocator.recordPages))
    Console.write(" holding the page allocator's records\n")

    Threads.setUp()
    Console.prepareInput()
    Console.write("Thread stacks ")
    Console.write(decimal: UInt(StackPool.count))
    Console.write(" of ")
    writeSize(StackPool.slotSize - pageSize)
    Console.write(", each over a guard page\n")

    Platform.startInterrupts()
    Platform.startSerialInput()
    Platform.startTimer(ticksPerSecond: Clock.ticksPerSecond)
    Console.write("Timer ticking at ")
    Console.write(decimal: Clock.ticksPerSecond)
    Console.write(" Hz\n")

    Cores.startOthers()
    Console.write("Cores ")
    Console.write(decimal: UInt(Cores.runningCount))
    Console.write(" running; threads run on core 0\n")

    // The shell runs in a thread of its own, and the boot thread waits for
    // it, which is for good: it ends only by turning the machine off.
    let shell: ThreadID
    do {
        shell = try Threads.start(name: "shell") {
            var shell = Shell(terminal: SerialTerminal())
            shell.run()
        }
    } catch {
        panic("Can't start the shell's thread.")
    }
    Console.write("Type help for a list of commands.\n")
    _ = try? Threads.join(shell)
    panic("The shell ended.")
}

/// Writes "<label><start> to <end> (<size>)".
private func writeRange(_ label: StaticString, _ range: MemoryRange) {
    Console.write(label)
    Console.write(hex: range.start)
    Console.write(" to ")
    Console.write(hex: range.end)
    Console.write(" (")
    writeSize(range.size)
    Console.write(")")
}

/// Writes a size in MiB when it's a whole number of them, and in KiB
/// otherwise, rounded up.
private func writeSize(_ bytes: UInt) {
    let mebibyte: UInt = 1024 * 1024
    if bytes % mebibyte == 0 {
        Console.write(decimal: bytes / mebibyte)
        Console.write(" MiB")
    } else {
        Console.write(decimal: bytes / 1024 + (bytes % 1024 == 0 ? 0 : 1))
        Console.write(" KiB")
    }
}
