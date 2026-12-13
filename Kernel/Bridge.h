// C declarations for Swift: hardware access Swift can't express, the
// assembly routines in each Arch/<arch>/Boot.S, the C runtime, and linker
// script symbols.
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// Implemented in Runtime/Runtime.c.
void *memset(void *destination, int value, size_t count);
void *memcpy(void *restrict destination, const void *restrict source, size_t count);
void *memmove(void *destination, const void *source, size_t count);
int memcmp(const void *left, const void *right, size_t count);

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

// The 4 KiB guard pages under the stack and the exception stack, from the
// linker script. Boot.S leaves them unmapped.
static inline uintptr_t stack_guard_address(void) {
    extern char __stack_guard[];
    return (uintptr_t)__stack_guard;
}

static inline uintptr_t exception_stack_guard_address(void) {
    extern char __exception_stack_guard[];
    return (uintptr_t)__exception_stack_guard;
}

// The thread stack pool and the size of each slot in it, guard page
// included, from the linker script. THREAD_STACK_SLOT is an absolute
// symbol, so its address is its value. Boot.S leaves the first 4 KiB of
// every slot unmapped.
static inline uintptr_t thread_stacks_start_address(void) {
    extern char __thread_stacks[];
    return (uintptr_t)__thread_stacks;
}

static inline uintptr_t thread_stacks_end_address(void) {
    extern char __thread_stacks_end[];
    return (uintptr_t)__thread_stacks_end;
}

static inline uintptr_t thread_stack_slot_size(void) {
    extern char THREAD_STACK_SLOT[];
    return (uintptr_t)THREAD_STACK_SLOT;
}

// The page tables each Boot.S builds in .bss. boot_page_table is the table
// Swift adds RAM to: the level 1 table on aarch64, and the page directory
// pointer table under the first PML4 entry on x86_64. The pool holds
// zeroed tables for Kernel/Core/Paging.swift to take.
static inline uintptr_t boot_page_table_address(void) {
    extern char boot_page_table[];
    return (uintptr_t)boot_page_table;
}

static inline uintptr_t page_table_pool_start_address(void) {
    extern char page_table_pool[];
    return (uintptr_t)page_table_pool;
}

static inline uintptr_t page_table_pool_end_address(void) {
    extern char page_table_pool_end[];
    return (uintptr_t)page_table_pool_end;
}

// Makes page table entries Swift added visible to the CPU's table walks.
// Only for entries that were empty: changing or removing one needs more.
void arch_page_tables_changed(void);

// The thread table's size: the boot thread, and one thread for each stack
// in the pool linker.ld lays out. Threads.capacity must match.
#define THREAD_TABLE_CAPACITY 17

// Each thread's stack pointer while it isn't running, which
// arch_switch_threads writes. From Runtime/Threads.c.
extern uintptr_t thread_stack_pointers[THREAD_TABLE_CAPACITY];

static inline uintptr_t *thread_stack_pointers_address(void) {
    return thread_stack_pointers;
}

// Switches threads: saves the registers a function must keep in a frame
// on the current stack, stores the stack pointer at `save_stack_pointer`,
// moves to `next_stack_pointer`, and returns into the thread whose frame
// is there. Call it with interrupts disabled. From Boot.S.
void arch_switch_threads(uintptr_t *save_stack_pointer, uintptr_t next_stack_pointer);

// Builds the frame of a thread that hasn't run under `stack_top`, so
// switching to the returned stack pointer starts it in thread_entry, in
// Threads.swift. From Boot.S.
uintptr_t arch_prepare_thread_stack(uintptr_t stack_top);

// Fills the registers a function must keep, and the floating-point
// rounding mode, from `pattern`, calls `yield`, and returns 1 if they all
// survived, or 0 if not, for the Threads suite. From Boot.S; only test
// kernels link it.
uint64_t registers_survive_switch(uint64_t pattern, void (*yield)(void));

// Moves the stack pointer to `stack_pointer` and writes to the stack, for
// the BadStack suite. From Boot.S; only test kernels link it.
_Noreturn void fault_on_stack(uintptr_t stack_pointer);

// The most cores the kernel runs on. Cores.capacity, the core stacks in
// each linker.ld, and CORE_CAPACITY in x86_64's Boot.S must match.
#define CORE_CAPACITY 8

// Each core's hardware ID, by number, which Cores.record writes and
// x86_64's Boot.S searches for a starting core's number, and each core's
// timer ticks, which only that core writes. From Runtime/Cores.c.
extern uint64_t core_hardware_ids[CORE_CAPACITY];
extern volatile uint64_t core_ticks[CORE_CAPACITY];

static inline uint64_t *core_hardware_ids_address(void) {
    return core_hardware_ids;
}

static inline void core_count_tick(uint64_t number) {
    core_ticks[number] += 1;
}

static inline uint64_t core_tick_count(uint64_t number) {
    return core_ticks[number];
}

// The stacks each core after the first starts on, from the linker script:
// CORE_STACK_SLOT bytes per core from core 1, each a guard page, the
// core's stack, another guard page, and CORE_EXCEPTION_STACK bytes of
// exception stack. Boot.S leaves both guard pages unmapped.
static inline uintptr_t core_stacks_start_address(void) {
    extern char __core_stacks[];
    return (uintptr_t)__core_stacks;
}

static inline uintptr_t core_stacks_end_address(void) {
    extern char __core_stacks_end[];
    return (uintptr_t)__core_stacks_end;
}

static inline uintptr_t core_stack_slot_size(void) {
    extern char CORE_STACK_SLOT[];
    return (uintptr_t)CORE_STACK_SLOT;
}

static inline uintptr_t core_exception_stack_size(void) {
    extern char CORE_EXCEPTION_STACK[];
    return (uintptr_t)CORE_EXCEPTION_STACK;
}

// Fills every general-purpose and SIMD register it may use with a pattern,
// counts `iterations` down, and returns 1 if every register still holds
// its pattern, or 0 if an interrupt changed one, for the Timer suite.
// From Boot.S; only test kernels link it.
uint64_t registers_survive_interrupts(uint64_t iterations);

// Overwrites every register a function may change, for test kernels'
// interrupt handlers. From Boot.S; only test kernels link it.
void scramble_caller_saved_registers(void);

// Test fixtures, from Testing/Fixtures.S. Only test kernels link them.
static inline uintptr_t fixture_virt_dtb_address(void) {
    extern char fixture_virt_dtb[];
    return (uintptr_t)fixture_virt_dtb;
}

static inline size_t fixture_virt_dtb_size(void) {
    extern char fixture_virt_dtb[], fixture_virt_dtb_end[];
    return (size_t)(fixture_virt_dtb_end - fixture_virt_dtb);
}

static inline uintptr_t fixture_reserved_dtb_address(void) {
    extern char fixture_reserved_dtb[];
    return (uintptr_t)fixture_reserved_dtb;
}

static inline size_t fixture_reserved_dtb_size(void) {
    extern char fixture_reserved_dtb[], fixture_reserved_dtb_end[];
    return (size_t)(fixture_reserved_dtb_end - fixture_reserved_dtb);
}

static inline uintptr_t fixture_interrupts_dtb_address(void) {
    extern char fixture_interrupts_dtb[];
    return (uintptr_t)fixture_interrupts_dtb;
}

static inline size_t fixture_interrupts_dtb_size(void) {
    extern char fixture_interrupts_dtb[], fixture_interrupts_dtb_end[];
    return (size_t)(fixture_interrupts_dtb_end - fixture_interrupts_dtb);
}

static inline uintptr_t fixture_cores_dtb_address(void) {
    extern char fixture_cores_dtb[];
    return (uintptr_t)fixture_cores_dtb;
}

static inline size_t fixture_cores_dtb_size(void) {
    extern char fixture_cores_dtb[], fixture_cores_dtb_end[];
    return (size_t)(fixture_cores_dtb_end - fixture_cores_dtb);
}

static inline uintptr_t fixture_pvh_start_info_address(void) {
    extern char fixture_pvh_start_info[];
    return (uintptr_t)fixture_pvh_start_info;
}

// The size of start_info and its memory map, which follows it.
static inline size_t fixture_pvh_start_info_size(void) {
    extern char fixture_pvh_start_info[], fixture_pvh_start_info_end[];
    return (size_t)(fixture_pvh_start_info_end - fixture_pvh_start_info);
}

static inline uintptr_t fixture_scratch_address(void) {
    extern char fixture_scratch[];
    return (uintptr_t)fixture_scratch;
}

static inline size_t fixture_scratch_size(void) {
    extern char fixture_scratch[], fixture_scratch_end[];
    return (size_t)(fixture_scratch_end - fixture_scratch);
}

#if defined(__aarch64__)
// Unmasks IRQs (PSTATE.I, through DAIFClr bit 1).
static inline void arch_enable_interrupts(void) {
    __asm__ volatile("msr daifclr, #2" : : : "memory");
}

// Waits for an interrupt with IRQs masked, for the idle thread. WFI still
// wakes the core for an IRQ that's pending while masked (Arm ARM D1.6.2),
// and it's taken once IRQs are unmasked, so one arriving after the idle
// thread last looked for work isn't missed.
static inline void arch_idle_wait(void) {
    __asm__ volatile("wfi" : : : "memory");
}

// Masks IRQs and returns DAIF as it was, for arch_restore_interrupts.
static inline uint64_t arch_disable_interrupts(void) {
    uint64_t daif;
    __asm__ volatile("mrs %0, daif\n\tmsr daifset, #2" : "=r"(daif) : : "memory");
    return daif;
}

// Whether IRQs are unmasked: DAIF.I, bit 7, is clear.
static inline bool arch_interrupts_enabled(void) {
    uint64_t daif;
    __asm__ volatile("mrs %0, daif" : "=r"(daif));
    return (daif & (1 << 7)) == 0;
}

// Puts DAIF back as arch_disable_interrupts found it.
static inline void arch_restore_interrupts(uint64_t daif) {
    __asm__ volatile("msr daif, %0" : : "r"(daif) : "memory");
}

// Waits for an interrupt, or returns at once if one is already pending.
static inline void arch_wait_for_interrupt(void) {
    __asm__ volatile("wfi" : : : "memory");
}

// The generic timer's EL1 virtual timer (Arm ARM D11.2): its frequency in
// Hz (CNTFRQ_EL0), its count (CNTVCT_EL0, after an isb so the read isn't
// taken early), and its compare value and control (CNTV_CVAL_EL0 and
// CNTV_CTL_EL0).
static inline uint64_t arch_timer_frequency(void) {
    uint64_t value;
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(value));
    return value;
}

static inline uint64_t arch_timer_count(void) {
    uint64_t value;
    __asm__ volatile("isb\n\tmrs %0, cntvct_el0" : "=r"(value) : : "memory");
    return value;
}

static inline void arch_timer_set_deadline(uint64_t count) {
    __asm__ volatile("msr cntv_cval_el0, %0\n\tisb" : : "r"(count) : "memory");
}

static inline uint64_t arch_timer_deadline(void) {
    uint64_t value;
    __asm__ volatile("mrs %0, cntv_cval_el0" : "=r"(value));
    return value;
}

static inline void arch_timer_set_control(uint64_t value) {
    __asm__ volatile("msr cntv_ctl_el0, %0\n\tisb" : : "r"(value) : "memory");
}

// This core's number in Cores, kept in TPIDR_EL1, which only EL1 and
// above can read or write (Arm ARM D19.2.144). Boot.S sets it to 0 on the
// first core before any Swift runs.
static inline uint64_t arch_core_number(void) {
    uint64_t number;
    __asm__ volatile("mrs %0, tpidr_el1" : "=r"(number));
    return number;
}

static inline void arch_set_core_number(uint64_t number) {
    __asm__ volatile("msr tpidr_el1, %0" : : "r"(number) : "memory");
}

// This core's affinity fields from MPIDR_EL1 (Arm ARM D19.2.101): Aff3 in
// bits 39:32 and Aff2 to Aff0 in bits 23:0, as a device tree's /cpus
// nodes give them in reg.
static inline uint64_t arch_core_hardware_id(void) {
    uint64_t mpidr;
    __asm__ volatile("mrs %0, mpidr_el1" : "=r"(mpidr));
    return mpidr & 0xFF00FFFFFFull;
}

// Tells the core it's spinning on a lock (YIELD, Arm ARM C6.2.411).
static inline void arch_spin_hint(void) {
    __asm__ volatile("yield" : : : "memory");
}

// Where each core after the first starts, from Boot.S, for PSCI CPU_ON.
static inline uintptr_t secondary_entry_address(void) {
    extern char secondary_entry[];
    return (uintptr_t)secondary_entry;
}

// PSCI CPU_ON: starts the core whose MPIDR affinity is `target` at
// `entry`, with `context` in x0. Returns 0, or a negative PSCI error.
// From Boot.S.
int64_t arch_psci_cpu_on(uint64_t target, uint64_t entry, uint64_t context);

uint64_t arch_current_el(void);
uint64_t arch_system_control(void);
void arch_psci_system_off(void);
void arch_semihosting_exit(uint64_t status);
_Noreturn void arch_halt(void);
#endif

#if defined(__x86_64__)
// Each core's number in Cores, from Runtime/Cores.c: entry n holds n. A
// core's GS base (the IA32_GS_BASE MSR, 0xC0000101) points to its own
// entry, so reading %gs:0 gives its number in one load. Boot.S points the
// first core's at entry 0 before any Swift runs.
extern uint64_t core_numbers[CORE_CAPACITY];

static inline uint64_t arch_core_number(void) {
    uint64_t number;
    __asm__ volatile("movq %%gs:0, %0" : "=r"(number));
    return number;
}

static inline void arch_set_core_number(uint64_t number) {
    uint64_t address = (uint64_t)(uintptr_t)&core_numbers[number];
    __asm__ volatile("wrmsr" : : "c"(0xC0000101), "a"((uint32_t)address), "d"((uint32_t)(address >> 32)) : "memory");
}

// The real-mode code each core after the first starts in, from Boot.S,
// which the platform copies below 1 MiB, where a startup IPI can send a
// core. It must be copied to AP_TRAMPOLINE_ADDRESS, which it's assembled
// for.
#define AP_TRAMPOLINE_ADDRESS 0x8000

static inline uintptr_t ap_trampoline_address(void) {
    extern char ap_trampoline[];
    return (uintptr_t)ap_trampoline;
}

static inline size_t ap_trampoline_size(void) {
    extern char ap_trampoline[], ap_trampoline_end[];
    return (size_t)(ap_trampoline_end - ap_trampoline);
}

// This core's initial APIC ID, from CPUID leaf 1's EBX bits 31:24 (Intel
// SDM Vol. 2A, CPUID), as ACPI's MADT lists it.
static inline uint64_t arch_core_hardware_id(void) {
    uint32_t eax, ebx, ecx, edx;
    __asm__ volatile("cpuid" : "=a"(eax), "=b"(ebx), "=c"(ecx), "=d"(edx) : "a"(1), "c"(0));
    return ebx >> 24;
}

// Tells the core it's spinning on a lock (PAUSE, Intel SDM Vol. 2B).
static inline void arch_spin_hint(void) {
    __asm__ volatile("pause" : : : "memory");
}

// Sets RFLAGS.IF, so interrupts are delivered.
static inline void arch_enable_interrupts(void) {
    __asm__ volatile("sti" : : : "memory");
}

// Waits for an interrupt with interrupts disabled, for the idle thread:
// sti enables them only after the next instruction (Intel SDM Vol. 2B,
// STI), so none can arrive between it and hlt and be missed. The handler
// runs as hlt wakes, then cli disables them again.
static inline void arch_idle_wait(void) {
    __asm__ volatile("sti\n\thlt\n\tcli" : : : "memory");
}

// Clears RFLAGS.IF and returns RFLAGS as it was, for
// arch_restore_interrupts.
static inline uint64_t arch_disable_interrupts(void) {
    uint64_t flags;
    __asm__ volatile("pushfq\n\tpopq %0\n\tcli" : "=r"(flags) : : "memory");
    return flags;
}

// Whether interrupts are enabled: RFLAGS.IF, bit 9.
static inline bool arch_interrupts_enabled(void) {
    uint64_t flags;
    __asm__ volatile("pushfq\n\tpopq %0" : "=r"(flags));
    return (flags & (1 << 9)) != 0;
}

// Enables interrupts again if RFLAGS.IF (bit 9) was set when
// arch_disable_interrupts ran.
static inline void arch_restore_interrupts(uint64_t flags) {
    if (flags & (1 << 9)) {
        __asm__ volatile("sti" : : : "memory");
    }
}

// Waits for an interrupt. Interrupts must be enabled, or it never returns.
static inline void arch_wait_for_interrupt(void) {
    __asm__ volatile("hlt" : : : "memory");
}

// x86 I/O port access, which has its own instructions and address space.
static inline uint8_t port_read8(uint16_t port) {
    uint8_t value;
    __asm__ volatile("inb %1, %0" : "=a"(value) : "Nd"(port));
    return value;
}

static inline void port_write8(uint16_t port, uint8_t value) {
    __asm__ volatile("outb %0, %1" : : "a"(value), "Nd"(port));
}

static inline void port_write16(uint16_t port, uint16_t value) {
    __asm__ volatile("outw %0, %1" : : "a"(value), "Nd"(port));
}

// Reads a model-specific register.
static inline uint64_t msr_read(uint32_t msr) {
    uint32_t low, high;
    __asm__ volatile("rdmsr" : "=a"(low), "=d"(high) : "c"(msr));
    return ((uint64_t)high << 32) | low;
}

// CPUID's EDX for `leaf`, subleaf 0.
static inline uint32_t cpuid_edx(uint32_t leaf) {
    uint32_t eax, ebx, ecx, edx;
    __asm__ volatile("cpuid" : "=a"(eax), "=b"(ebx), "=c"(ecx), "=d"(edx) : "a"(leaf), "c"(0));
    return edx;
}

_Noreturn void arch_halt(void);
#endif
