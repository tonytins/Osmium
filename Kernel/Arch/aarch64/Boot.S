// Entry point and the few routines Swift can't express on aarch64.
//
// QEMU boots the kernel as a Linux arm64 Image (Linux's
// Documentation/arch/arm64/booting.rst): a flat binary that starts with the
// header below. It loads the Image at the start of RAM plus text_offset,
// puts a device tree in RAM, and jumps to the first byte at EL1 with the
// MMU and caches off, the device tree's address in x0, and x1 to x3 zero.
// primary_entry builds the boot map and turns the MMU and caches on before
// any Swift or C runs, since compiled code may make unaligned accesses,
// which fault with the MMU off. On QEMU's virt machine, cores other than
// the first start powered off, but park any that arrive anyway so a
// different firmware can't run two copies of the kernel.

// Memory attributes (MAIR_EL1, Arm ARM D19.2.97). Index 0 is Device-nGnRE
// (0x04), for device registers. Index 1 is Normal memory, inner and outer
// write-back with read and write allocation (0xFF).
    .equ    MAIR_VALUE, (0x04 << 0) | (0xFF << 8)

// TCR_EL1 (Arm ARM D19.2.139): T0SZ (bits 5:0) of 25 gives 39-bit
// addresses, so translation starts at level 1. IRGN0 and ORGN0 (bits 9:8
// and 11:10) of 0b01 make table walks write-back cached, and SH0 (bits
// 13:12) of 0b11 inner shareable. TG0 (bits 15:14) of 0b00 is the 4 KiB
// granule. EPD1 (bit 23) turns off walks through TTBR1_EL1, which the
// kernel doesn't use, and TG1 (bits 31:30) still needs a valid granule,
// 0b10 for 4 KiB. primary_entry fills in IPS.
    .equ    TCR_VALUE, 25 | (1 << 8) | (1 << 10) | (3 << 12) | (1 << 23) | (2 << 30)

// Descriptors (Arm ARM D8.3.1): at levels 1 and 2, bits 1:0 = 0b01 is a
// block and 0b11 points to the next level's table; at level 3, 0b11 is a
// 4 KiB page. In blocks and pages, AttrIndx (bits 4:2) picks a MAIR_EL1
// index, AP (bits 7:6) = 0b00 is read and write at EL1 only, SH (bits 9:8)
// = 0b11 is inner shareable, AF (bit 10) is the access flag, which faults
// when clear, and PXN and UXN (bits 53 and 54) forbid running code there.
    .equ    BLOCK_DESCRIPTOR, 0b01
    .equ    ACCESS_FLAG, 1 << 10
    .equ    INNER_SHAREABLE, 3 << 8
    .equ    PRIVILEGED_NO_EXECUTE, 1 << 53
    .equ    UNPRIVILEGED_NO_EXECUTE, 1 << 54
    .equ    BOOT_DEVICE_BLOCK, 0x00000000 | BLOCK_DESCRIPTOR | (0 << 2) | ACCESS_FLAG | PRIVILEGED_NO_EXECUTE | UNPRIVILEGED_NO_EXECUTE
    .equ    TABLE_DESCRIPTOR, 0b11
    .equ    PAGE_DESCRIPTOR, 0b11
    .equ    BOOT_RAM_ATTRIBUTES, (1 << 2) | INNER_SHAREABLE | ACCESS_FLAG | UNPRIVILEGED_NO_EXECUTE
    .equ    RAM_START, 0x40000000

// Turns the MMU and caches on with the boot map, which primary_entry
// built, for the first core and each one after. Uses x0 to x2.
    .macro  turn_on_mmu
    ldr     x0, =MAIR_VALUE
    msr     mair_el1, x0

    // TCR_EL1.IPS, bits 34:32, from ID_AA64MMFR0_EL1.PARange, bits 3:0,
    // capped at 0b101 (48 bits): 52 bits needs a TCR_EL1.DS this map
    // doesn't use.
    ldr     x0, =TCR_VALUE
    mrs     x1, id_aa64mmfr0_el1
    and     x1, x1, #0xf
    mov     x2, #5
    cmp     x1, x2
    csel    x1, x1, x2, ls
    bfi     x0, x1, #32, #3
    msr     tcr_el1, x0

    ldr     x0, =boot_page_table
    msr     ttbr0_el1, x0
    isb
    tlbi    vmalle1
    dsb     nsh
    isb

    // SCTLR_EL1 (Arm ARM D19.2.118): M (bit 0) turns the MMU on, C (bit 2)
    // the data cache, and I (bit 12) the instruction cache. Clear A (bit 1)
    // so unaligned accesses to normal memory don't fault.
    mrs     x0, sctlr_el1
    ldr     x1, =((1 << 0) | (1 << 2) | (1 << 12))
    orr     x0, x0, x1
    bic     x0, x0, #(1 << 1)
    msr     sctlr_el1, x0
    isb
    ic      iallu
    dsb     nsh
    isb
    .endm

    .section .text.boot, "ax"
    .global _start
_start:
    // The Image header, 64 bytes. code0 jumps over the rest.
    b       primary_entry           // code0
    nop                             // code1
    .quad   0x80000                 // text_offset: linker.ld puts the kernel 512 KiB into RAM
    .quad   __kernel_size           // image_size, including .bss and the stacks
    .quad   0                       // flags: little-endian, any page size, at the start of RAM
    .quad   0, 0, 0                 // res2 to res4
    .ascii  "ARM\x64"               // magic
    .long   0                       // res5: no PE/COFF header

primary_entry:
    mov     x19, x0                 // the device tree's address, for kmain

    mrs     x0, mpidr_el1
    and     x0, x0, #0xff           // MPIDR_EL1.Aff0: this core's number
    cbnz    x0, park

    // The kernel isn't position independent: every absolute address in it
    // assumes it runs where linker.ld put it. adr gives where it was
    // actually loaded, so a loader that chose another place is caught
    // before anything uses an absolute address.
    adr     x0, _start
    ldr     x1, =_start
    cmp     x0, x1
    adr     x2, wrong_address_message
    b.ne    boot_panic

    // The boot map uses the 4 KiB granule. ID_AA64MMFR0_EL1.TGran4, bits
    // 31:28, is 0b1111 when the CPU doesn't have it (Arm ARM D19.2.64).
    mrs     x0, id_aa64mmfr0_el1
    ubfx    x0, x0, #28, #4
    cmp     x0, #0xf
    adr     x2, no_4k_granule_message
    b.eq    boot_panic

    // Allow FP and SIMD at EL1 (CPACR_EL1.FPEN, bits 21:20 = 0b11). Swift and
    // clang use SIMD registers for copies, which trap without this.
    mov     x0, #(3 << 20)
    msr     cpacr_el1, x0
    isb

    ldr     x0, =__stack_top
    mov     sp, x0

    // TPIDR_EL1 holds this core's number in Cores (Bridge.h,
    // arch_core_number). It's UNKNOWN at reset, and the first core is 0.
    msr     tpidr_el1, xzr

    ldr     x0, =exception_vectors
    msr     vbar_el1, x0
    isb

    // Zero .bss, which holds the boot map. Stores are 8-byte aligned, so
    // they don't fault with the MMU off.
    ldr     x0, =__bss_start
    ldr     x1, =__bss_end
1:  cmp     x0, x1
    b.hs    2f
    str     xzr, [x0], #8
    b       1b

    // The boot map, identity-mapped. Level 1 entry 0 is a 1 GiB block of
    // device memory, holding QEMU virt's UART, GIC, and other devices.
    // Entry 1, the first 1 GiB of RAM, holding the kernel and the device
    // tree, points to a level 2 table of 2 MiB blocks. Its first two
    // entries, the 4 MiB holding the kernel, point to level 3 tables of
    // 4 KiB pages instead, so the guard page under each stack can be left
    // unmapped and a stack overflow faults. linker.ld checks the kernel
    // fits. Platform.mappedMemory describes the same map.
2:  ldr     x0, =boot_page_table
    ldr     x1, =BOOT_DEVICE_BLOCK
    str     x1, [x0]
    ldr     x1, =boot_level2_table
    orr     x1, x1, #TABLE_DESCRIPTOR
    str     x1, [x0, #8]

    ldr     x0, =boot_level2_table
    ldr     x1, =(RAM_START | BLOCK_DESCRIPTOR | BOOT_RAM_ATTRIBUTES)
    mov     x2, #512
4:  str     x1, [x0], #8
    add     x1, x1, #0x200000
    subs    x2, x2, #1
    b.ne    4b
    ldr     x0, =boot_level2_table
    ldr     x1, =boot_level3_tables
    orr     x1, x1, #TABLE_DESCRIPTOR
    str     x1, [x0]
    add     x1, x1, #0x1000
    str     x1, [x0, #8]

    ldr     x0, =boot_level3_tables
    ldr     x1, =(RAM_START | PAGE_DESCRIPTOR | BOOT_RAM_ATTRIBUTES)
    mov     x2, #1024
5:  str     x1, [x0], #8
    add     x1, x1, #0x1000
    subs    x2, x2, #1
    b.ne    5b

    ldr     x0, =boot_level3_tables
    ldr     x2, =RAM_START
    ldr     x1, =__stack_guard
    sub     x1, x1, x2
    lsr     x1, x1, #12
    str     xzr, [x0, x1, lsl #3]
    ldr     x1, =__exception_stack_guard
    sub     x1, x1, x2
    lsr     x1, x1, #12
    str     xzr, [x0, x1, lsl #3]
    // And the guard page at the start of each slot in the thread stack
    // pool, THREAD_STACK_SLOT bytes apart (linker.ld).
    ldr     x1, =__thread_stacks
    ldr     x3, =__thread_stacks_end
    ldr     x4, =THREAD_STACK_SLOT
6:  cmp     x1, x3
    b.hs    7f
    sub     x5, x1, x2
    lsr     x5, x5, #12
    str     xzr, [x0, x5, lsl #3]
    add     x1, x1, x4
    b       6b
7:
    // And the two guard pages in each core's slot of the core stacks,
    // at its start and under its exception stack (linker.ld).
    ldr     x1, =__core_stacks
    ldr     x3, =__core_stacks_end
    ldr     x4, =CORE_STACK_SLOT
    ldr     x6, =(CORE_EXCEPTION_STACK + 4096)
8:  cmp     x1, x3
    b.hs    9f
    sub     x5, x1, x2
    lsr     x5, x5, #12
    str     xzr, [x0, x5, lsl #3]
    add     x5, x1, x4
    sub     x5, x5, x6
    sub     x5, x5, x2
    lsr     x5, x5, #12
    str     xzr, [x0, x5, lsl #3]
    add     x1, x1, x4
    b       8b
9:

    // .bss and the stacks were written with the caches off. Invalidate any
    // stale lines a boot loader left for them, so turning the caches on
    // doesn't bring old data back. The line size is 4 << CTR_EL0.DminLine
    // (bits 19:16) bytes (Arm ARM D19.2.34). The image itself was cleaned
    // by the boot loader, as Linux's booting.rst requires.
    mrs     x2, ctr_el0
    ubfx    x2, x2, #16, #4
    mov     x3, #4
    lsl     x3, x3, x2
    sub     x4, x3, #1
    ldr     x0, =__bss_start
    bic     x0, x0, x4
    ldr     x1, =__kernel_end
3:  dc      ivac, x0
    add     x0, x0, x3
    cmp     x0, x1
    b.lo    3b
    dsb     sy

    turn_on_mmu

    mov     x0, x19
    bl      kmain                   // never returns

// Writes the message at x2 straight to the PL011 UART at QEMU virt's
// address and stops. It runs before the MMU is on, so only PC-relative
// addressing is safe and Swift can't run. Registers are from the PL011
// Technical Reference Manual: UARTDR at offset 0x00, and UARTFR at 0x18
// with TXFF (transmit FIFO full) in bit 5.
boot_panic:
    mov     x3, #0x09000000
1:  ldrb    w4, [x2], #1
    cbz     w4, park
2:  ldr     w5, [x3, #0x18]
    tbnz    w5, #5, 2b
    str     w4, [x3]
    b       1b

wrong_address_message:
    .asciz  "KERNEL PANIC: The kernel was loaded at the wrong address. Load it 512 KiB into RAM, at 0x40080000.\r\n"
no_4k_granule_message:
    .asciz  "KERNEL PANIC: This CPU doesn't support 4 KiB pages.\r\n"
    .balign 4

park:
    wfe
    b       park

// Where each core after the first starts, from PSCI CPU_ON (PSCI spec
// section 6.4), at EL1 with the MMU and caches off and its number in Cores,
// the call's context ID, in x0. Nothing in memory is read before the MMU is
// on, when it's coherent with what the first core wrote: the stack comes
// from linker symbols, and the page tables are the first core's.
    .global secondary_entry
secondary_entry:
    mov     x19, x0

    mov     x0, #(3 << 20)          // CPACR_EL1.FPEN, as primary_entry
    msr     cpacr_el1, x0
    isb

    msr     tpidr_el1, x19

    // The stack top: __core_stacks + n * CORE_STACK_SLOT, less the
    // exception stack and its guard page (linker.ld).
    ldr     x0, =__core_stacks
    ldr     x1, =CORE_STACK_SLOT
    madd    x0, x19, x1, x0
    ldr     x1, =(CORE_EXCEPTION_STACK + 4096)
    sub     x0, x0, x1
    mov     sp, x0

    ldr     x0, =exception_vectors
    msr     vbar_el1, x0
    isb

    turn_on_mmu

    mov     x0, x19
    bl      core_main               // never returns
    b       arch_halt

    .text

// The exception vector table: 16 entries of 128 bytes, 2 KiB aligned (Arm
// ARM D1.10.2). Entry 5, an IRQ while the kernel runs on SP_EL1, goes to
// interrupt_entry, which returns. Every other entry passes its index to
// exception_common, which moves to the exception stack and hands the
// syndrome registers to arch_exception in Exceptions.swift. Nothing
// returns from there, so no registers are saved.
    .balign 2048
exception_vectors:
    .irp    index, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
    .balign 128
    .if     \index == 5
    b       interrupt_entry
    .else
    mov     x0, #\index
    b       exception_common
    .endif
    .endr

exception_common:
    mrs     x1, esr_el1
    mrs     x2, elr_el1
    mrs     x3, far_el1
    // This core's exception stack: the first core's own, or
    // __core_stacks + n * CORE_STACK_SLOT for core n (linker.ld).
    mrs     x5, tpidr_el1
    ldr     x4, =__exception_stack_top
    cbz     x5, 1f
    ldr     x4, =__core_stacks
    ldr     x6, =CORE_STACK_SLOT
    madd    x4, x5, x6, x4
1:  mov     sp, x4
    bl      arch_exception          // never returns
    b       arch_halt

// An interrupt, on the interrupted code's stack. The CPU masked
// interrupts on the way in, so another can't arrive until eret. Save every
// register the AAPCS64 lets arch_interrupt change: x0 to x18, x29, x30, all
// of v0 to v31 (only the low 64 bits of v8 to v15 are preserved by
// callees, and Swift copies through SIMD registers), FPSR, and FPCR, with
// ELR_EL1 and SPSR_EL1 for eret. The frame is 720 bytes, a multiple of 16
// so sp stays aligned.
    .equ    INTERRUPT_FRAME, 720
interrupt_entry:
    sub     sp, sp, #INTERRUPT_FRAME
    stp     x0, x1, [sp, #0]
    stp     x2, x3, [sp, #16]
    stp     x4, x5, [sp, #32]
    stp     x6, x7, [sp, #48]
    stp     x8, x9, [sp, #64]
    stp     x10, x11, [sp, #80]
    stp     x12, x13, [sp, #96]
    stp     x14, x15, [sp, #112]
    stp     x16, x17, [sp, #128]
    stp     x18, x29, [sp, #144]
    mrs     x0, elr_el1
    stp     x30, x0, [sp, #160]
    mrs     x0, spsr_el1
    mrs     x1, fpsr
    stp     x0, x1, [sp, #176]
    mrs     x0, fpcr
    str     x0, [sp, #192]
    stp     q0, q1, [sp, #208]
    stp     q2, q3, [sp, #240]
    stp     q4, q5, [sp, #272]
    stp     q6, q7, [sp, #304]
    stp     q8, q9, [sp, #336]
    stp     q10, q11, [sp, #368]
    stp     q12, q13, [sp, #400]
    stp     q14, q15, [sp, #432]
    stp     q16, q17, [sp, #464]
    stp     q18, q19, [sp, #496]
    stp     q20, q21, [sp, #528]
    stp     q22, q23, [sp, #560]
    stp     q24, q25, [sp, #592]
    stp     q26, q27, [sp, #624]
    stp     q28, q29, [sp, #656]
    stp     q30, q31, [sp, #688]

    bl      arch_interrupt

    ldp     q0, q1, [sp, #208]
    ldp     q2, q3, [sp, #240]
    ldp     q4, q5, [sp, #272]
    ldp     q6, q7, [sp, #304]
    ldp     q8, q9, [sp, #336]
    ldp     q10, q11, [sp, #368]
    ldp     q12, q13, [sp, #400]
    ldp     q14, q15, [sp, #432]
    ldp     q16, q17, [sp, #464]
    ldp     q18, q19, [sp, #496]
    ldp     q20, q21, [sp, #528]
    ldp     q22, q23, [sp, #560]
    ldp     q24, q25, [sp, #592]
    ldp     q26, q27, [sp, #624]
    ldp     q28, q29, [sp, #656]
    ldp     q30, q31, [sp, #688]
    ldr     x0, [sp, #192]
    msr     fpcr, x0
    ldp     x0, x1, [sp, #176]
    msr     spsr_el1, x0
    msr     fpsr, x1
    ldp     x30, x0, [sp, #160]
    msr     elr_el1, x0
    ldp     x18, x29, [sp, #144]
    ldp     x16, x17, [sp, #128]
    ldp     x14, x15, [sp, #112]
    ldp     x12, x13, [sp, #96]
    ldp     x10, x11, [sp, #80]
    ldp     x8, x9, [sp, #64]
    ldp     x6, x7, [sp, #48]
    ldp     x4, x5, [sp, #32]
    ldp     x2, x3, [sp, #16]
    ldp     x0, x1, [sp, #0]
    add     sp, sp, #INTERRUPT_FRAME
    eret

// void arch_page_tables_changed(void): a store barrier, so the table walker
// sees entries Swift added before anything uses them, then a context
// synchronization. Entries that were invalid aren't in the TLB, so none
// needs invalidating (Arm ARM D8.13.1).
    .global arch_page_tables_changed
arch_page_tables_changed:
    dsb     ishst
    isb
    ret

// uint64_t arch_system_control(void): SCTLR_EL1, for the suites to check
// the MMU and caches are on.
    .global arch_system_control
arch_system_control:
    mrs     x0, sctlr_el1
    ret

// uint64_t arch_current_el(void): the exception level, from CurrentEL bits 3:2.
    .global arch_current_el
arch_current_el:
    mrs     x0, CurrentEL
    ubfx    x0, x0, #2, #2
    ret

// void arch_psci_system_off(void): PSCI SYSTEM_OFF (function 0x84000008,
// PSCI spec section 5.10). QEMU's virt machine takes PSCI calls through HVC
// when it doesn't emulate EL2 or EL3. Returns only if the call failed.
    .global arch_psci_system_off
arch_psci_system_off:
    ldr     w0, =0x84000008
    hvc     #0
    ret

// int64_t arch_psci_cpu_on(uint64_t target, uint64_t entry, uint64_t
// context): PSCI CPU_ON (function 0xC4000003, PSCI spec section 5.6),
// through HVC as for SYSTEM_OFF. Starts the core whose MPIDR affinity is
// target at entry, with context in x0. Returns 0, or a negative PSCI
// error, such as -4 (ALREADY_ON).
    .global arch_psci_cpu_on
arch_psci_cpu_on:
    mov     x3, x2
    mov     x2, x1
    mov     x1, x0
    ldr     w0, =0xC4000003
    hvc     #0
    ret

// void arch_semihosting_exit(uint64_t status): ask QEMU to exit with
// `status`, through Arm semihosting's SYS_EXIT_EXTENDED (operation 0x20,
// with reason ADP_Stopped_ApplicationExit, 0x20026). QEMU only listens with
// -semihosting-config enable=on; without it, hlt #0xf000 is an undefined
// instruction.
    .global arch_semihosting_exit
arch_semihosting_exit:
    sub     sp, sp, #16
    ldr     x1, =0x20026
    stp     x1, x0, [sp]
    mov     x1, sp
    mov     w0, #0x20
    hlt     #0xf000
    add     sp, sp, #16
    ret

// void fault_on_stack(uintptr_t stack_pointer): move the stack to
// stack_pointer and store to it, for the BadStack suite. Only test kernels
// call it, and --gc-sections drops it from the kernel.
    .section .text.fault_on_stack, "ax"
    .global fault_on_stack
fault_on_stack:
    mov     sp, x0
    str     x1, [sp, #-16]!
    b       arch_halt

// void scramble_caller_saved_registers(void): overwrite every register the
// AAPCS64 lets a function change: x0 to x18, v0 to v7 and v16 to v31, and
// the upper halves of v8 to v15, whose lower halves callees preserve.
// Test kernels call it at the start of every interrupt, so a register the
// interrupt path forgot to save is always lost, not only when the handler
// happens to use it. --gc-sections drops it from the kernel.
    .section .text.scramble_caller_saved_registers, "ax"
    .global scramble_caller_saved_registers
scramble_caller_saved_registers:
    mov     x9, #0x5A5A
    .irp    n, 0, 1, 2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    dup     v\n\().2d, x9
    .endr
    .irp    n, 8, 9, 10, 11, 12, 13, 14, 15
    mov     v\n\().d[1], x9
    .endr
    .irp    n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18
    mov     x\n, x9
    .endr
    ret

// uint64_t registers_survive_interrupts(uint64_t iterations): fill x1 to
// x28 and all of v0 to v31 with patterns, count x0 down from iterations,
// then return 1 if every one still holds its pattern, or 0 if not, for
// the Timer suite. Ticks arrive during the count, so a register the
// interrupt path forgot to save shows up here. x29 and x30 stay as they
// are. Only test kernels call it, and --gc-sections drops it from the
// kernel.
    .section .text.registers_survive_interrupts, "ax"
    .global registers_survive_interrupts
registers_survive_interrupts:
    stp     x29, x30, [sp, #-160]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]
    stp     d8, d9, [sp, #96]
    stp     d10, d11, [sp, #112]
    stp     d12, d13, [sp, #128]
    stp     d14, d15, [sp, #144]
    .irp    n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    mov     x9, #(0x100 + \n)
    dup     v\n\().2d, x9
    .endr
    .irp    n, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28
    movz    x\n, #(0xA500 + \n), lsl #48
    movk    x\n, #\n
    .endr
1:  subs    x0, x0, #1
    b.ne    1b
    .irp    n, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28
    movz    x0, #(0xA500 + \n), lsl #48
    movk    x0, #\n
    cmp     x\n, x0
    b.ne    2f
    .endr
    .irp    n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    umov    x0, v\n\().d[0]
    cmp     x0, #(0x100 + \n)
    b.ne    2f
    umov    x0, v\n\().d[1]
    cmp     x0, #(0x100 + \n)
    b.ne    2f
    .endr
    mov     x0, #1
    b       3f
2:  mov     x0, #0
3:  ldp     d14, d15, [sp, #144]
    ldp     d12, d13, [sp, #128]
    ldp     d10, d11, [sp, #112]
    ldp     d8, d9, [sp, #96]
    ldp     x27, x28, [sp, #80]
    ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #160
    ret

// The frame a thread that isn't running keeps at the top of its stack:
// everything the AAPCS64 says a function must keep, which is x19 to x29,
// the return address in x30, the low halves of v8 to v15 (d8 to d15), and
// FPCR, whose rounding and other mode bits callers rely on too. x30 is
// where arch_switch_threads returns to when the thread runs again.
//
//   0: x19 x20   16: x21 x22   32: x23 x24   48: x25 x26   64: x27 x28
//   80: x29 x30  96: d8 d9    112: d10 d11  128: d12 d13  144: d14 d15
//   160: FPCR    168: unused, to keep sp 16-byte aligned
    .equ    SWITCH_FRAME, 176

// void arch_switch_threads(uintptr_t *save_stack_pointer,
//                          uintptr_t next_stack_pointer): push the frame,
// store the stack pointer at save_stack_pointer, move to
// next_stack_pointer, pop that thread's frame, and return into it. Call it
// with interrupts masked. Registers a function may change are already
// saved by the caller, as for any call.
    .section .text.arch_switch_threads, "ax"
    .global arch_switch_threads
arch_switch_threads:
    sub     sp, sp, #SWITCH_FRAME
    stp     x19, x20, [sp, #0]
    stp     x21, x22, [sp, #16]
    stp     x23, x24, [sp, #32]
    stp     x25, x26, [sp, #48]
    stp     x27, x28, [sp, #64]
    stp     x29, x30, [sp, #80]
    stp     d8, d9, [sp, #96]
    stp     d10, d11, [sp, #112]
    stp     d12, d13, [sp, #128]
    stp     d14, d15, [sp, #144]
    mrs     x9, fpcr
    str     x9, [sp, #160]
    mov     x9, sp
    str     x9, [x0]

    mov     sp, x1
    ldr     x9, [sp, #160]
    msr     fpcr, x9
    ldp     d14, d15, [sp, #144]
    ldp     d12, d13, [sp, #128]
    ldp     d10, d11, [sp, #112]
    ldp     d8, d9, [sp, #96]
    ldp     x29, x30, [sp, #80]
    ldp     x27, x28, [sp, #64]
    ldp     x25, x26, [sp, #48]
    ldp     x23, x24, [sp, #32]
    ldp     x21, x22, [sp, #16]
    ldp     x19, x20, [sp, #0]
    add     sp, sp, #SWITCH_FRAME
    ret

// uintptr_t arch_prepare_thread_stack(uintptr_t stack_top): build a frame
// under stack_top for a thread that hasn't run, with every register zero,
// this thread's FPCR, and thread_start as the return address, and return
// the stack pointer for arch_switch_threads to move to. stack_top must be
// 16-byte aligned.
    .section .text.arch_prepare_thread_stack, "ax"
    .global arch_prepare_thread_stack
arch_prepare_thread_stack:
    sub     x0, x0, #SWITCH_FRAME
    mov     x9, x0
    mov     x10, #(SWITCH_FRAME / 16)
1:  stp     xzr, xzr, [x9], #16
    subs    x10, x10, #1
    b.ne    1b
    adrp    x9, thread_start
    add     x9, x9, :lo12:thread_start
    str     x9, [x0, #88]
    mrs     x9, fpcr
    str     x9, [x0, #160]
    ret

// Where a new thread's first switch returns to, on its own stack. x29 is
// zero, so a backtrace stops here. thread_entry, in Threads.swift, runs
// the thread and never returns.
    .section .text.thread_start, "ax"
thread_start:
    bl      thread_entry
    b       arch_halt

// uint64_t registers_survive_switch(uint64_t pattern, void (*yield)(void)):
// fill x19 to x28 and d8 to d15 with pattern plus the register's number,
// set FPCR.RMode (bits 23:22) to pattern's low two bits, call yield, and
// return 1 if every one still holds what it was given, or 0 if not, for
// the Threads suite. FPCR is put back before returning. Only test kernels
// call it, and --gc-sections drops it from the kernel.
    .section .text.registers_survive_switch, "ax"
    .global registers_survive_switch
registers_survive_switch:
    stp     x29, x30, [sp, #-176]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]
    stp     d8, d9, [sp, #96]
    stp     d10, d11, [sp, #112]
    stp     d12, d13, [sp, #128]
    stp     d14, d15, [sp, #144]
    mrs     x9, fpcr
    stp     x9, x0, [sp, #160]
    .irp    n, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28
    add     x\n, x0, #\n
    .endr
    .irp    n, 8, 9, 10, 11, 12, 13, 14, 15
    add     x9, x0, #\n
    fmov    d\n, x9
    .endr
    ldr     x9, [sp, #160]
    bfi     x9, x0, #22, #2
    msr     fpcr, x9
    blr     x1
    ldr     x10, [sp, #168]
    .irp    n, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28
    add     x9, x10, #\n
    cmp     x\n, x9
    b.ne    2f
    .endr
    .irp    n, 8, 9, 10, 11, 12, 13, 14, 15
    fmov    x11, d\n
    add     x9, x10, #\n
    cmp     x11, x9
    b.ne    2f
    .endr
    mrs     x9, fpcr
    ubfx    x9, x9, #22, #2
    and     x11, x10, #3
    cmp     x9, x11
    b.ne    2f
    mov     x0, #1
    b       3f
2:  mov     x0, #0
3:  ldr     x9, [sp, #160]
    msr     fpcr, x9
    ldp     d14, d15, [sp, #144]
    ldp     d12, d13, [sp, #128]
    ldp     d10, d11, [sp, #112]
    ldp     d8, d9, [sp, #96]
    ldp     x27, x28, [sp, #80]
    ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #176
    ret

    .text
// void arch_halt(void): mask interrupts and stop this core for good.
    .global arch_halt
arch_halt:
    msr     daifset, #0xf
1:  wfi
    b       1b

    .section .bss
// The boot map's level 1 table: 512 entries of 1 GiB, 4 KiB aligned for
// TTBR0_EL1. Paging.swift adds RAM beyond the boot map to it.
    .balign 4096
    .global boot_page_table
boot_page_table:
    .skip   4096
// The first 1 GiB of RAM in 2 MiB blocks, and its first 4 MiB in 4 KiB
// pages.
boot_level2_table:
    .skip   4096
boot_level3_tables:
    .skip   2 * 4096

// Level 2 tables for Paging.swift. RAM is mapped in 1 GiB blocks, so only
// a range that starts or ends inside a GiB needs one: one or two for each
// RAM range. Four covers QEMU's virt machine, which has one.
    .balign 4096
    .global page_table_pool, page_table_pool_end
page_table_pool:
    .skip   4 * 4096
page_table_pool_end:
