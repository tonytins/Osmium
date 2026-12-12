SWIFT_TARGET := aarch64-none-none-elf
CLANG_TARGET := aarch64-none-elf

# The MMU is off, so all memory is Device memory, where an unaligned access
# faults. Strict alignment keeps the compilers from emitting any until the
# MMU is set up.
ARCH_SWIFTFLAGS := -Xcc -mstrict-align
ARCH_CFLAGS := -mstrict-align

# QEMU boots a flat Linux arm64 Image (see Boot.S), which is how it knows to
# pass a device tree in x0.
BOOT_IMAGE_FORMAT := binary

QEMU := qemu-system-aarch64
QEMU_FLAGS := -M virt -cpu cortex-a72 -m 128M

# Test kernels stop QEMU through semihosting (Platform.exitQEMU).
QEMU_TEST_FLAGS := -semihosting-config enable=on,target=native
