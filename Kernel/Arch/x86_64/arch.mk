SWIFT_TARGET := x86_64-unknown-none-elf
CLANG_TARGET := x86_64-unknown-none-elf

# Interrupts and exceptions push onto the current stack, so code can't keep
# data in the 128 bytes below the stack pointer that the SysV ABI allows.
ARCH_SWIFTFLAGS := -Xcc -mno-red-zone
ARCH_CFLAGS := -mno-red-zone

# -nic none leaves out the iPXE network boot ROM, which otherwise prints a
# banner and waits for a keypress before the kernel loads.
QEMU := qemu-system-x86_64
QEMU_FLAGS := -M q35 -m 128M -smp 4 -nic none

# Test kernels stop QEMU through the isa-debug-exit device (Platform.exitQEMU).
QEMU_TEST_FLAGS := -device isa-debug-exit,iobase=0xf4,iosize=0x04
