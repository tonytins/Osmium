// Entry point and the few routines Swift can't express on aarch64.
//
// QEMU boots the kernel as a Linux arm64 Image (Linux's
// Documentation/arch/arm64/booting.rst): a flat binary that starts with the
// header below. It loads the Image at the start of RAM plus text_offset,
// puts a device tree in RAM, and jumps to the first byte at EL1 with the
// MMU and caches off, the device tree's address in x0, and x1 to x3 zero.
// On QEMU's virt machine, cores other than the first start powered off, but
// park any that arrive anyway so a different firmware can't run two copies
// of the kernel.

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
    b.ne    wrong_address

    // Allow FP and SIMD at EL1 (CPACR_EL1.FPEN, bits 21:20 = 0b11). Swift and
    // clang use SIMD registers for copies, which trap without this.
    mov     x0, #(3 << 20)
    msr     cpacr_el1, x0
    isb

    ldr     x0, =__stack_top
    mov     sp, x0

    ldr     x0, =exception_vectors
    msr     vbar_el1, x0
    isb

    ldr     x0, =__bss_start
    ldr     x1, =__bss_end
1:  cmp     x0, x1
    b.hs    2f
    str     xzr, [x0], #8
    b       1b

2:  mov     x0, x19
    bl      kmain                   // never returns

// Writes a message straight to the PL011 UART at QEMU virt's address and
// stops. Only PC-relative addressing is safe here, so Swift can't run.
// Registers are from the PL011 Technical Reference Manual: UARTDR at offset
// 0x00, and UARTFR at 0x18 with TXFF (transmit FIFO full) in bit 5.
wrong_address:
    adr     x2, wrong_address_message
    mov     x3, #0x09000000
1:  ldrb    w4, [x2], #1
    cbz     w4, park
2:  ldr     w5, [x3, #0x18]
    tbnz    w5, #5, 2b
    str     w4, [x3]
    b       1b

wrong_address_message:
    .asciz  "KERNEL PANIC: Osmium was loaded at the wrong address. It must start 512 KiB into RAM, at 0x40080000.\r\n"
    .balign 4

park:
    wfe
    b       park

    .text

// The exception vector table: 16 entries of 128 bytes, 2 KiB aligned (Arm
// ARM D1.10.2). Each entry passes its index to exception_common, which
// moves to the exception stack and hands the syndrome registers to
// arch_exception in Exceptions.swift. Nothing returns from there, so no
// registers are saved.
    .balign 2048
exception_vectors:
    .irp    index, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
    .balign 128
    mov     x0, #\index
    b       exception_common
    .endr

exception_common:
    mrs     x1, esr_el1
    mrs     x2, elr_el1
    mrs     x3, far_el1
    ldr     x4, =__exception_stack_top
    mov     sp, x4
    bl      arch_exception          // never returns
    b       arch_halt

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

// void arch_halt(void): mask interrupts and stop this core for good.
    .global arch_halt
arch_halt:
    msr     daifset, #0xf
1:  wfi
    b       1b
