// C declarations for Swift: hardware access Swift can't express, the
// assembly routines in each Arch/<arch>/Boot.S, and linker script symbols.
#pragma once

#include <stdint.h>

// Volatile access to a memory-mapped device register. The compiler won't
// remove, merge, or reorder these against each other.
static inline uint32_t mmio_read32(uintptr_t address) {
    return *(volatile uint32_t *)address;
}

static inline void mmio_write32(uintptr_t address, uint32_t value) {
    *(volatile uint32_t *)address = value;
}

// The kernel image's bounds, from the linker script.
static inline uintptr_t kernel_image_start(void) {
    extern char __kernel_start[];
    return (uintptr_t)__kernel_start;
}

static inline uintptr_t kernel_image_end(void) {
    extern char __kernel_end[];
    return (uintptr_t)__kernel_end;
}

#if defined(__aarch64__)
uint64_t arch_current_el(void);
void arch_psci_system_off(void);
_Noreturn void arch_halt(void);
#endif
