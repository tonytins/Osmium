# Builds the Osmium kernel for one architecture and boots it in QEMU.
#
#   make                  build build/$(ARCH)/osmium.elf
#   make run              build and boot; the serial port is your terminal,
#                         and Ctrl-C quits
#   make clean            remove build/
#
# ARCH picks a folder under Kernel/Arch/. Each one provides an arch.mk with
# its compiler targets, flags, and QEMU command.

ARCH ?= aarch64

SUPPORTED_ARCHS := $(notdir $(patsubst %/,%,$(dir $(wildcard Kernel/Arch/*/arch.mk))))
ARCH_DIR := Kernel/Arch/$(ARCH)
ifeq ($(wildcard $(ARCH_DIR)/arch.mk),)
$(error Unsupported ARCH '$(ARCH)'. Supported: $(SUPPORTED_ARCHS))
endif
include $(ARCH_DIR)/arch.mk

# The kernel needs a swift.org toolchain: it ships the Embedded Swift standard
# library for bare-metal targets, plus the clang and ld.lld that match it.
SWIFTC ?= swiftc
TOOLCHAIN_BIN ?= $(shell $(SWIFTC) -print-target-info 2>/dev/null | sed -n 's|.*"runtimeResourcePath": "\(.*\)/lib/swift".*|\1/bin|p')
CLANG := $(TOOLCHAIN_BIN)/clang
LD := $(TOOLCHAIN_BIN)/ld.lld
EMBEDDED_STDLIB := $(TOOLCHAIN_BIN)/../lib/swift/embedded/$(SWIFT_TARGET)

BUILD := build/$(ARCH)
KERNEL := $(BUILD)/osmium.elf

SWIFT_SOURCES := $(sort $(wildcard Kernel/Core/*.swift) $(wildcard $(ARCH_DIR)/*.swift))
C_SOURCES := $(sort $(wildcard Kernel/Runtime/*.c))
ASM_SOURCES := $(sort $(wildcard $(ARCH_DIR)/*.S))

SWIFT_OBJECT := $(BUILD)/swift/Kernel.o
C_OBJECTS := $(C_SOURCES:Kernel/%.c=$(BUILD)/%.o)
ASM_OBJECTS := $(ASM_SOURCES:Kernel/%.S=$(BUILD)/%.o)
OBJECTS := $(ASM_OBJECTS) $(SWIFT_OBJECT) $(C_OBJECTS)

# -ffreestanding keeps the C importer from reaching for the host's C
# headers, such as the macOS SDK's or glibc's stdint.h.
#
# -function-sections lets the linker drop the parts of the Swift runtime that
# nothing calls, such as the allocator entry points, so the kernel doesn't
# need a heap until it uses one.
SWIFTFLAGS := -target $(SWIFT_TARGET) -swift-version 6 \
	-enable-experimental-feature Embedded -wmo -parse-as-library \
	-module-name Kernel -module-cache-path $(BUILD)/module-cache \
	-Osize -g \
	-Xfrontend -disable-stack-protector -Xfrontend -function-sections \
	-import-bridging-header Kernel/Bridge.h -Xcc -ffreestanding \
	$(ARCH_SWIFTFLAGS)

CFLAGS := --target=$(CLANG_TARGET) -std=c11 -ffreestanding -fno-builtin -nostdlib \
	-ffunction-sections -O2 -g -Wall -Wextra -Werror -IKernel -MMD -MP \
	$(ARCH_CFLAGS)

LDFLAGS := -T $(ARCH_DIR)/linker.ld --gc-sections -nostdlib -static

# Rebuild everything when the build settings change.
BUILD_INPUTS := Makefile $(ARCH_DIR)/arch.mk

.PHONY: all run clean check-toolchain help

all: $(KERNEL)

$(KERNEL): $(OBJECTS) $(ARCH_DIR)/linker.ld
	$(LD) $(LDFLAGS) -o $@ $(OBJECTS)

$(SWIFT_OBJECT): $(SWIFT_SOURCES) Kernel/Bridge.h $(BUILD_INPUTS) | check-toolchain
	@mkdir -p $(dir $@)
	$(SWIFTC) $(SWIFTFLAGS) -c $(SWIFT_SOURCES) -o $@

$(BUILD)/%.o: Kernel/%.c $(BUILD_INPUTS) | check-toolchain
	@mkdir -p $(dir $@)
	$(CLANG) $(CFLAGS) -c $< -o $@

$(BUILD)/%.o: Kernel/%.S $(BUILD_INPUTS) | check-toolchain
	@mkdir -p $(dir $@)
	$(CLANG) $(CFLAGS) -c $< -o $@

check-toolchain:
	@test -n "$(TOOLCHAIN_BIN)" || { echo "error: couldn't run '$(SWIFTC) -print-target-info'. Install a swift.org toolchain, or set SWIFTC." >&2; exit 1; }
	@test -x "$(LD)" || { echo "error: $(LD) not found. The kernel needs a swift.org toolchain, which includes ld.lld." >&2; exit 1; }
	@test -d "$(EMBEDDED_STDLIB)" || { echo "error: $(EMBEDDED_STDLIB) not found. This toolchain has no Embedded Swift library for $(SWIFT_TARGET); use a swift.org toolchain, not Xcode's." >&2; exit 1; }

run: $(KERNEL)
	$(QEMU) $(QEMU_FLAGS) -display none -serial stdio -no-reboot -kernel $(KERNEL)

clean:
	rm -rf build

help:
	@echo "make [all|run|clean] [ARCH=$(SUPPORTED_ARCHS)]"

-include $(C_OBJECTS:.o=.d) $(ASM_OBJECTS:.o=.d)
