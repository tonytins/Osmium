/// The kernel's entry point. Each architecture's Boot.S calls it once, on
/// the first core, with a stack set up and `.bss` zeroed.
@_cdecl("kmain")
func kmain() -> Never {
    Platform.checkBootState()

    Console.write("Osmium ")
    Console.write(Version.text)
    Console.write(" booting on ")
    Console.write(Platform.architecture)
    Console.write(" (")
    Console.write(Platform.machine)
    Console.write(")\n")

    let start = kernel_image_start()
    let end = kernel_image_end()
    Console.write("Kernel image ")
    Console.write(hex: start)
    Console.write(" to ")
    Console.write(hex: end)
    Console.write(" (")
    Console.write(decimal: (end - start + 1023) / 1024)
    Console.write(" KiB)\n")

    Console.write("Nothing left to do. Powering off.\n")
    Platform.powerOff()
}
