/// Stops the kernel with a message. Use it when carrying on would mean
/// running with bad state.
func panic(_ message: StaticString) -> Never {
    Console.write("KERNEL PANIC: ")
    Console.write(message)
    Console.write("\n")
    Platform.halt()
}
