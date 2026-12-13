/// Runs `body` with interrupts disabled, then puts them back as they were,
/// so nothing else on this core runs in the middle of it: not an interrupt
/// handler, and not another thread. Other cores carry on, so state they
/// share needs a `SpinLock`, which disables interrupts too. Calls can
/// nest. Keep `body` short, since ticks wait while it runs.
func withInterruptsDisabled<Result, Failure: Error>(_ body: () throws(Failure) -> Result) throws(Failure) -> Result {
    let interrupts = arch_disable_interrupts()
    defer { arch_restore_interrupts(interrupts) }
    return try body()
}
