extension Shell {
    /// Every command, in the order `help` lists them.
    static var commands: [ShellCommand<T>] {
        [
            ShellCommand(name: "help", summary: "List the commands", run: { shell, _ in shell.help() }),
            ShellCommand(name: "version", summary: "Show Osmium's version and the machine", run: { shell, _ in shell.version() }),
            ShellCommand(name: "uptime", summary: "Show how long since the boot", run: { shell, _ in shell.uptime() }),
            ShellCommand(name: "mem", summary: "Show the memory in use and free", run: { shell, _ in shell.memory() }),
            ShellCommand(name: "threads", summary: "List the threads", run: { shell, _ in shell.threads() }),
            ShellCommand(name: "kill", summary: "End a thread: kill <number>", run: { shell, words in shell.kill(words) }),
            ShellCommand(name: "sleep", summary: "Wait: sleep <milliseconds>", run: { shell, words in shell.sleep(words) }),
            ShellCommand(name: "panic", summary: "Stop the kernel with a panic, to test it", run: { shell, _ in shell.panicOnPurpose() }),
            ShellCommand(name: "fault", summary: "Read memory that isn't mapped, to test faults", run: { shell, _ in shell.fault() }),
            ShellCommand(name: "poweroff", summary: "Turn the machine off", run: { shell, _ in shell.powerOff() }),
        ]
    }

    mutating func help() {
        let width = Self.commands.reduce(0) { max($0, $1.name.utf8CodeUnitCount) } + 2
        for command in Self.commands {
            terminal.write("  ")
            terminal.write(command.name, paddedTo: width)
            terminal.write(command.summary)
            terminal.write("\n")
        }
    }

    mutating func version() {
        terminal.write("Osmium ")
        terminal.write(Version.text)
        terminal.write(" on ")
        terminal.write(Platform.architecture)
        terminal.write(" (")
        terminal.write(Platform.machine)
        terminal.write(")\n")
    }

    /// "Up 1:02:03.450, 372345 ticks at 100 Hz": hours, minutes,
    /// seconds, and milliseconds.
    mutating func uptime() {
        let milliseconds = Clock.uptime
        let seconds = milliseconds / 1000
        terminal.write("Up ")
        terminal.write(decimal: seconds / 3600)
        terminal.write(":")
        terminal.write(decimal: seconds / 60 % 60, zeroPaddedTo: 2)
        terminal.write(":")
        terminal.write(decimal: seconds % 60, zeroPaddedTo: 2)
        terminal.write(".")
        terminal.write(decimal: milliseconds % 1000, zeroPaddedTo: 3)
        terminal.write(", ")
        let ticks = Clock.ticks
        terminal.write(decimal: ticks)
        terminal.write(ticks == 1 ? " tick at " : " ticks at ")
        terminal.write(decimal: Clock.ticksPerSecond)
        terminal.write(" Hz\n")
    }

    mutating func memory() {
        let (free, total, records) = memoryLock.withLock {
            (UInt(pageAllocator.freePages), UInt(pageAllocator.totalPages), UInt(pageAllocator.recordPages))
        }
        terminal.write("Pages   ")
        terminal.write(decimal: total - free)
        terminal.write(" in use, ")
        terminal.write(decimal: free)
        terminal.write(" free (")
        terminal.write(size: free * pageSize)
        terminal.write("), of ")
        terminal.write(size: pageSize)
        terminal.write(" each, and ")
        terminal.write(decimal: records)
        terminal.write(" holding the page allocator's records\n")
        terminal.write("Heap    ")
        terminal.write(decimal: memoryLock.withLock { heap.allocations })
        terminal.write(" allocations since the boot\n")
        terminal.write("Input   ")
        terminal.write(decimal: UInt(Console.waitingInput))
        terminal.write(" bytes waiting, ")
        terminal.write(decimal: Console.droppedInput)
        terminal.write(" dropped since the boot\n")
    }

    /// One line per thread: its number, which `kill` takes, what it's
    /// doing, the processor time it has had, and its name.
    mutating func threads() {
        terminal.write("     #  State               Time  Name\n")
        for thread in Threads.list() {
            terminal.write(decimal: UInt(thread.id.entry), width: 6)
            terminal.write("  ")
            writeState(thread.state, core: thread.core)
            terminal.write(decimal: thread.ticks * Clock.millisecondsPerTick, width: 7)
            terminal.write(" ms  ")
            thread.name.withBytes { terminal.write(bytes: $0) }
            terminal.write("\n")
        }
    }

    /// Writes a thread's state in 14 columns, with the core a running
    /// thread is on.
    private mutating func writeState(_ state: ThreadState, core: Int?) {
        switch state {
        case .free: terminal.write("free", paddedTo: 14)
        case .ready: terminal.write("ready", paddedTo: 14)
        case .running:
            guard let core else {
                terminal.write("running", paddedTo: 14)
                return
            }
            terminal.write("running on ")
            terminal.write(decimal: UInt(core))
            var digits = 0
            formatDecimal(UInt(core)) { _ in digits += 1 }
            for _ in (11 + digits)..<max(14, 11 + digits) {
                terminal.write(UInt8(ascii: " "))
            }
        case .finished: terminal.write("finished", paddedTo: 14)
        case .blocked(.time): terminal.write("sleeping", paddedTo: 14)
        case .blocked(.item): terminal.write("waiting", paddedTo: 14)
        case .blocked(.ending(let other)):
            terminal.write("joining ")
            terminal.write(decimal: UInt(other.entry))
            var digits = 0
            formatDecimal(UInt(other.entry)) { _ in digits += 1 }
            for _ in (8 + digits)..<max(14, 8 + digits) {
                terminal.write(UInt8(ascii: " "))
            }
        }
    }

    /// Ends the thread whose number `threads` shows.
    mutating func kill(_ words: [ArraySlice<UInt8>]) {
        guard words.count == 1, let number = parseDecimal(words[0]) else {
            terminal.write("kill needs one thread number, as threads shows them.\n")
            return
        }
        guard let thread = Threads.list().first(where: { UInt($0.id.entry) == number }) else {
            terminal.write("There's no thread ")
            terminal.write(decimal: number)
            terminal.write(".\n")
            return
        }
        guard thread.state != .finished else {
            writeThread(thread, capitalized: true)
            terminal.write(" has already ended.\n")
            return
        }
        do throws(ThreadError) {
            try Threads.end(thread.id)
            terminal.write("Ended ")
            writeThread(thread, capitalized: false)
            terminal.write(".\n")
        } catch .endingItself {
            terminal.write("The shell can't end its own thread.\n")
        } catch .notEndable {
            writeThread(thread, capitalized: true)
            terminal.write(" never ends.\n")
        } catch {
            // It went between listing and ending.
            terminal.write("There's no thread ")
            terminal.write(decimal: number)
            terminal.write(".\n")
        }
    }

    /// "Thread 3 (name)", or "thread 3 (name)".
    private mutating func writeThread(_ thread: ThreadInfo, capitalized: Bool) {
        terminal.write(capitalized ? "Thread " : "thread ")
        terminal.write(decimal: UInt(thread.id.entry))
        terminal.write(" (")
        thread.name.withBytes { terminal.write(bytes: $0) }
        terminal.write(")")
    }

    /// Blocks the shell for the milliseconds given, up to a day.
    mutating func sleep(_ words: [ArraySlice<UInt8>]) {
        let day: UInt = 24 * 60 * 60 * 1000
        guard words.count == 1, let milliseconds = parseDecimal(words[0]), milliseconds <= day else {
            terminal.write("sleep needs one time in milliseconds, up to a day (86400000).\n")
            return
        }
        Clock.sleep(milliseconds: milliseconds)
    }

    /// Stops the kernel through `panic`, to see the panic path work on
    /// a running system.
    mutating func panicOnPurpose() {
        panic("Panic requested from the shell.")
    }

    /// Reads `Platform.memoryLimit`, which neither architecture ever maps,
    /// so the exception handler reports it: a data abort on aarch64, a
    /// page fault on x86_64. Nothing comes back.
    mutating func fault() {
        terminal.write("Reading unmapped memory at ")
        terminal.write(hex: Platform.memoryLimit)
        terminal.write(".\n")
        let value = UnsafePointer<UInt64>(bitPattern: Platform.memoryLimit)!.pointee
        // Reached only if the read somehow succeeded; using the value
        // keeps the compiler from dropping the read.
        terminal.write("It read ")
        terminal.write(hex: UInt(value))
        terminal.write(", but should have faulted.\n")
    }

    mutating func powerOff() {
        terminal.write("Powering off.\n")
        Platform.powerOff()
    }
}

/// `word` read as a decimal number, or nil if it isn't one: only the
/// digits 0 to 9, at least one, and no more than fit in a `UInt`.
func parseDecimal(_ word: ArraySlice<UInt8>) -> UInt? {
    guard !word.isEmpty else {
        return nil
    }
    var value: UInt = 0
    for byte in word {
        guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) else {
            return nil
        }
        let (times, overflowed) = value.multipliedReportingOverflow(by: 10)
        let (sum, carried) = times.addingReportingOverflow(UInt(byte - UInt8(ascii: "0")))
        guard !overflowed, !carried else {
            return nil
        }
        value = sum
    }
    return value
}
