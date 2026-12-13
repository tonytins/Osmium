extension Shell {
    /// Every command, in the order `help` lists them.
    static var commands: [ShellCommand<T>] {
        [
            ShellCommand(name: "help", summary: "List the commands", run: { shell, _ in shell.help() }),
            ShellCommand(name: "version", summary: "Show Osmium's version and the machine", run: { shell, _ in shell.version() }),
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

    mutating func powerOff() {
        terminal.write("Powering off.\n")
        Platform.powerOff()
    }
}
