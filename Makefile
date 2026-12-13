# Builds the Osmium kernel for one architecture, boots it in QEMU, and runs
# the kernel test suites.
#
#   make                  build build/$(ARCH)/osmium.elf, and the image
#                         QEMU boots if that's another file
#   make run              build and boot; the serial port is your terminal,
#                         and Ctrl-C quits
#   make test             build every suite in Kernel/Tests and run each one
#                         in QEMU with osmium-test; SUITES=Name picks some
#   make debug            boot paused, waiting for lldb on port 1234
#   make debug-stop       stop the QEMU that make debug started
#   make version          print the version tools/version.sh works out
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
SWIFT ?= swift
SWIFTC ?= swiftc
TOOLCHAIN_BIN ?= $(shell $(SWIFTC) -print-target-info 2>/dev/null | sed -n 's|.*"runtimeResourcePath": "\(.*\)/lib/swift".*|\1/bin|p')
CLANG := $(TOOLCHAIN_BIN)/clang
LD := $(TOOLCHAIN_BIN)/ld.lld
OBJCOPY := $(TOOLCHAIN_BIN)/llvm-objcopy
EMBEDDED_STDLIB := $(TOOLCHAIN_BIN)/../lib/swift/embedded/$(SWIFT_TARGET)
# The Unicode data String needs for comparing, counting characters, and
# changing case. --gc-sections keeps only the tables a kernel uses.
SWIFT_LIBS := $(EMBEDDED_STDLIB)/libswiftUnicodeDataTables.a

# BUILD_ROOT can point outside the checkout, such as at a container's own
# disk, to keep one machine's build output away from another's.
BUILD_ROOT ?= build
BUILD := $(BUILD_ROOT)/$(ARCH)
KERNEL := $(BUILD)/osmium.elf

# What QEMU boots: the ELF itself, or, when arch.mk sets
# BOOT_IMAGE_FORMAT := binary, a flat copy of it made with llvm-objcopy,
# such as a Linux arm64 Image. lldb and llvm-symbolizer always use the ELF.
ifeq ($(BOOT_IMAGE_FORMAT),binary)
BOOT_SUFFIX := .bin
else
BOOT_SUFFIX := .elf
endif
BOOT_IMAGE := $(BUILD)/osmium$(BOOT_SUFFIX)

CORE_SWIFT_SOURCES := $(sort $(wildcard Kernel/Core/*.swift) $(wildcard $(ARCH_DIR)/*.swift) $(wildcard Kernel/Shell/*.swift))
# The real kernel prints its version; test kernels don't, so a new commit
# doesn't rebuild every suite.
VERSION_SWIFT := $(BUILD)/generated/Version.swift
KERNEL_SWIFT_SOURCES := $(CORE_SWIFT_SOURCES) $(sort $(wildcard Kernel/Main/*.swift)) $(VERSION_SWIFT)
TESTING_SWIFT_SOURCES := $(CORE_SWIFT_SOURCES) $(sort $(wildcard Kernel/Testing/*.swift))
# Test fixtures, such as a device tree included with .incbin. Every test
# kernel links them, and --gc-sections drops the ones a suite doesn't use.
TESTING_ASM_SOURCES := $(sort $(wildcard Kernel/Testing/*.S))
C_SOURCES := $(sort $(wildcard Kernel/Runtime/*.c))
ASM_SOURCES := $(sort $(wildcard $(ARCH_DIR)/*.S))

SWIFT_OBJECT := $(BUILD)/swift/Kernel.o
C_OBJECTS := $(C_SOURCES:Kernel/%.c=$(BUILD)/%.o)
ASM_OBJECTS := $(ASM_SOURCES:Kernel/%.S=$(BUILD)/%.o)
TESTING_ASM_OBJECTS := $(TESTING_ASM_SOURCES:Kernel/%.S=$(BUILD)/%.o)

SUITES ?= $(sort $(notdir $(patsubst %/,%,$(dir $(wildcard Kernel/Tests/*/*.swift)))))
TEST_KERNELS := $(SUITES:%=$(BUILD)/tests/%.elf)
TEST_BOOT_IMAGES := $(SUITES:%=$(BUILD)/tests/%$(BOOT_SUFFIX))
TEST_TIMEOUT ?= 60

# -ffreestanding keeps the C importer from reaching for the host's C
# headers, such as the macOS SDK's or glibc's stdint.h.
#
# -function-sections lets the linker drop the parts of the Swift runtime,
# and of the Unicode tables, that a kernel doesn't call.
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

QEMU_RUN_FLAGS := -display none -serial stdio -no-reboot

DEBUG_PORT ?= 1234
DEBUG_PIDFILE := $(BUILD)/qemu-debug.pid

# Rebuild everything when the build settings change.
BUILD_INPUTS := Makefile $(ARCH_DIR)/arch.mk

.PHONY: all run test debug debug-stop version clean check-toolchain help FORCE
.SECONDEXPANSION:

all: $(KERNEL) $(BOOT_IMAGE)

$(KERNEL): $(ASM_OBJECTS) $(SWIFT_OBJECT) $(C_OBJECTS) $(ARCH_DIR)/linker.ld
	$(LD) $(LDFLAGS) -o $@ $(ASM_OBJECTS) $(SWIFT_OBJECT) $(C_OBJECTS) $(SWIFT_LIBS)

$(SWIFT_OBJECT): $(KERNEL_SWIFT_SOURCES) Kernel/Bridge.h $(BUILD_INPUTS) | check-toolchain
	@mkdir -p $(dir $@)
	$(SWIFTC) $(SWIFTFLAGS) -c $(KERNEL_SWIFT_SOURCES) -o $@

# tools/version.sh runs on every build, but the file is only rewritten when
# the version changes, so an unchanged version doesn't rebuild the kernel.
$(VERSION_SWIFT): FORCE
	@mkdir -p $(dir $@)
	@version=$$(tools/version.sh) || exit 1; \
	{ echo "// Generated by the Makefile from tools/version.sh. Don't edit."; \
	  echo "enum Version {"; \
	  echo "    static let text: StaticString = \"$$version\""; \
	  echo "}"; } > $@.new; \
	if cmp -s $@.new $@; then rm $@.new; else mv $@.new $@; fi

FORCE:

version:
	@tools/version.sh

# A test kernel is the core, the test harness in Kernel/Testing, and one
# suite, built with KERNEL_TESTS so that a panic stops QEMU.
$(BUILD)/tests/%/Kernel.o: $(TESTING_SWIFT_SOURCES) $$(wildcard Kernel/Tests/%/*.swift) Kernel/Bridge.h $(BUILD_INPUTS) | check-toolchain
	@mkdir -p $(dir $@)
	$(SWIFTC) $(SWIFTFLAGS) -D KERNEL_TESTS -c $(TESTING_SWIFT_SOURCES) $(wildcard Kernel/Tests/$*/*.swift) -o $@

# Keep each suite's Swift object and ELF, which Make would otherwise delete
# as intermediate files and rebuild on every run.
.SECONDARY: $(SUITES:%=$(BUILD)/tests/%/Kernel.o) $(TEST_KERNELS)

$(BUILD)/tests/%.elf: $(ASM_OBJECTS) $(TESTING_ASM_OBJECTS) $(BUILD)/tests/%/Kernel.o $(C_OBJECTS) $(ARCH_DIR)/linker.ld
	$(LD) $(LDFLAGS) -o $@ $(ASM_OBJECTS) $(TESTING_ASM_OBJECTS) $(BUILD)/tests/$*/Kernel.o $(C_OBJECTS) $(SWIFT_LIBS)

# A flat binary keeps only what's loaded, from the first address to the
# last, so .bss and the stacks aren't in the file. The Image header's
# image_size tells the loader how much room they need.
$(BUILD)/%.bin: $(BUILD)/%.elf
	$(OBJCOPY) -O binary $< $@

$(BUILD)/%.o: Kernel/%.c $(BUILD_INPUTS) | check-toolchain
	@mkdir -p $(dir $@)
	$(CLANG) $(CFLAGS) -c $< -o $@

$(BUILD)/%.o: Kernel/%.S $(BUILD_INPUTS) | check-toolchain
	@mkdir -p $(dir $@)
	$(CLANG) $(CFLAGS) -c $< -o $@

check-toolchain:
	@test -n "$(TOOLCHAIN_BIN)" || { echo "error: couldn't run '$(SWIFTC) -print-target-info'. Install a swift.org toolchain, or set SWIFTC." >&2; exit 1; }
	@test -x "$(LD)" || { echo "error: $(LD) not found. The kernel needs a swift.org toolchain, which includes ld.lld." >&2; exit 1; }
	@test -x "$(OBJCOPY)" || { echo "error: $(OBJCOPY) not found. The kernel needs a swift.org toolchain, which includes llvm-objcopy." >&2; exit 1; }
	@test -d "$(EMBEDDED_STDLIB)" || { echo "error: $(EMBEDDED_STDLIB) not found. This toolchain has no Embedded Swift library for $(SWIFT_TARGET); use a swift.org toolchain, not Xcode's." >&2; exit 1; }

run: $(BOOT_IMAGE)
	$(QEMU) $(QEMU_FLAGS) $(QEMU_RUN_FLAGS) -kernel $(BOOT_IMAGE)

# Runs every suite, even after one fails, and fails if any did.
# TEST_RUNNER_FLAGS passes options to osmium-test, such as --format json.
# A suite's qemu-flags file, if it has one, adds QEMU options for that
# suite alone, such as more memory; QEMU takes the last -m it's given. Its
# input file, if it has one, is sent to its serial port when it asks.
test: $(TEST_BOOT_IMAGES)
	$(SWIFT) build --product osmium-test
	@runner="$$($(SWIFT) build --show-bin-path)/osmium-test"; status=0; \
	for kernel in $(TEST_BOOT_IMAGES); do \
		suite=$$(basename "$$kernel" $(BOOT_SUFFIX)); \
		suite_flags=$$(cat "Kernel/Tests/$$suite/qemu-flags" 2>/dev/null || true); \
		input="Kernel/Tests/$$suite/input"; \
		if [ -f "$$input" ]; then input_flag="--input $$input"; else input_flag=; fi; \
		"$$runner" --timeout $(TEST_TIMEOUT) $(TEST_RUNNER_FLAGS) $$input_flag -- \
			$(QEMU) $(QEMU_FLAGS) $(QEMU_TEST_FLAGS) $(QEMU_RUN_FLAGS) $$suite_flags -kernel "$$kernel" || status=1; \
	done; \
	exit $$status

# QEMU starts with the CPU stopped (-S) and its GDB server on a socket with
# wait=on, so it prints "QEMU waiting for connection" once the server is
# listening and runs nothing until a debugger attaches. Editors can wait for
# that line, as .vscode/tasks.json does.
debug: $(KERNEL) $(BOOT_IMAGE)
	@echo "Starting QEMU paused, with a GDB server on localhost:$(DEBUG_PORT)."
	@echo "Attach with: lldb $(KERNEL) -o 'gdb-remote localhost:$(DEBUG_PORT)'"
	$(QEMU) $(QEMU_FLAGS) $(QEMU_RUN_FLAGS) -S \
		-chardev socket,id=gdb,host=localhost,port=$(DEBUG_PORT),server=on,wait=on -gdb chardev:gdb \
		-pidfile $(DEBUG_PIDFILE) -kernel $(BOOT_IMAGE)

# Only kills the process in the pidfile if it's still a QEMU, in case the
# file is stale and its number now belongs to something else.
debug-stop:
	@if [ -f $(DEBUG_PIDFILE) ] && pid=$$(cat $(DEBUG_PIDFILE)) && ps -p "$$pid" -o comm= | grep -q qemu; then \
		kill "$$pid" && echo "Stopped QEMU ($$pid)."; \
	else \
		echo "No debug QEMU is running for $(ARCH)."; \
	fi
	@rm -f $(DEBUG_PIDFILE)

clean:
	rm -rf $(BUILD_ROOT)

help:
	@echo "make [all|run|test|debug|debug-stop|version|clean] [ARCH=$(SUPPORTED_ARCHS)] [SUITES=$(SUITES)]"

-include $(C_OBJECTS:.o=.d) $(ASM_OBJECTS:.o=.d) $(TESTING_ASM_OBJECTS:.o=.d)
