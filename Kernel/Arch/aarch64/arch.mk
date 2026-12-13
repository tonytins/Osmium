SWIFT_TARGET := aarch64-none-none-elf
CLANG_TARGET := aarch64-none-elf

# QEMU boots a flat Linux arm64 Image (see Boot.S), which is how it knows to
# pass a device tree in x0.
BOOT_IMAGE_FORMAT := binary

QEMU := qemu-system-aarch64
QEMU_FLAGS := -M virt -cpu cortex-a72 -m 128M -smp 4

# Test kernels stop QEMU through semihosting (Platform.exitQEMU).
QEMU_TEST_FLAGS := -semihosting-config enable=on,target=native
