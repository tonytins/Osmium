// Entry point and the few routines Swift can't express on x86_64.
//
// QEMU boots the kernel through PVH: it reads the entry point from the
// .note.Xen note below and jumps there in 32-bit protected mode, with
// paging off, flat segments, and no stack (PVH boot ABI, in Xen's
// docs/misc/pvh.pandoc). _start checks for long mode, builds page tables,
// switches to 64-bit mode, installs the exception handlers on their own
// stack, and calls kmain with start_info's address.

// The 64-bit TSS (Intel SDM Vol. 3A, section 8.7): offsets of the fields
// Boot.S sets, and its size.
    .equ    TSS_IST1, 36
    .equ    TSS_IO_MAP_BASE, 102
    .equ    TSS_SIZE, 104
// Each core has a TSS, TSS_STRIDE bytes apart, and a TSS descriptor at
// selector 0x18 + 16 * its number. CORE_CAPACITY must match Bridge.h's.
    .equ    TSS_STRIDE, 128
    .equ    CORE_CAPACITY, 8
// Where Platform.startCore copies ap_trampoline, which a startup IPI with
// vector 0x08 starts a core at (Intel SDM Vol. 3A, section 9.4.4.1). It
// must match Bridge.h's AP_TRAMPOLINE_ADDRESS.
    .equ    AP_TRAMPOLINE, 0x8000

// Xen ELF note type 18, XEN_ELFNOTE_PHYS32_ENTRY: the 32-bit entry address.
    .section .note.Xen, "a", @note
    .balign 4
    .long   4                       // name size, "Xen\0"
    .long   4                       // description size
    .long   18                      // type
    .asciz  "Xen"
    .long   _start

    .section .text.boot, "ax"
    .code32
    .global _start
_start:
    cli
    cld

    // PVH passes the start_info structure's address in ebx. CPUID
    // overwrites ebx, so keep it in ebp, which nothing below uses, for
    // kmain.
    mov     %ebx, %ebp

    // Long mode needs CPUID leaf 0x80000001, and its EDX bit 29 (LM).
    mov     $0x80000000, %eax
    cpuid
    cmp     $0x80000001, %eax
    jb      no_long_mode
    mov     $0x80000001, %eax
    cpuid
    bt      $29, %edx
    jnc     no_long_mode

    // Zero .bss, which holds the page tables.
    mov     $__bss_start, %edi
    mov     $__bss_end, %ecx
    sub     %edi, %ecx
    shr     $2, %ecx
    xor     %eax, %eax
    rep stosl

    // Identity-map the first 1 GiB with 2 MiB pages: one PML4 entry, one
    // PDPT entry, and 512 page directory entries. Bit 0 is present, bit 1
    // writable, and bit 7 (PS) makes a directory entry a 2 MiB page.
    mov     $boot_page_table, %eax
    or      $0x3, %eax
    mov     %eax, pml4
    mov     $page_directory, %eax
    or      $0x3, %eax
    mov     %eax, boot_page_table
    mov     $page_directory, %edi
    mov     $0x83, %eax
    mov     $512, %ecx
1:  mov     %eax, (%edi)
    add     $0x200000, %eax
    add     $8, %edi
    loop    1b

    // Map the first 4 MiB, which hold the kernel, with 4 KiB pages
    // instead, through two page tables under the first two directory
    // entries, so the guard page under each stack can be left unmapped
    // and a stack overflow faults. linker.ld checks the kernel fits.
    mov     $kernel_page_tables, %edi
    mov     $0x3, %eax
    mov     $1024, %ecx
1:  mov     %eax, (%edi)
    add     $0x1000, %eax
    add     $8, %edi
    loop    1b
    mov     $kernel_page_tables, %eax
    or      $0x3, %eax
    mov     %eax, page_directory
    add     $0x1000, %eax
    mov     %eax, page_directory + 8
    mov     $__stack_guard, %eax
    shr     $12, %eax
    movl    $0, kernel_page_tables(, %eax, 8)
    mov     $__exception_stack_guard, %eax
    shr     $12, %eax
    movl    $0, kernel_page_tables(, %eax, 8)
    // And the guard page at the start of each slot in the thread stack
    // pool, THREAD_STACK_SLOT bytes apart (linker.ld).
    mov     $__thread_stacks, %eax
2:  cmp     $__thread_stacks_end, %eax
    jae     3f
    mov     %eax, %ecx
    shr     $12, %ecx
    movl    $0, kernel_page_tables(, %ecx, 8)
    add     $THREAD_STACK_SLOT, %eax
    jmp     2b
3:
    // And the two guard pages in each core's slot of the core stacks, at
    // its start and under its exception stack (linker.ld).
    mov     $__core_stacks, %eax
2:  cmp     $__core_stacks_end, %eax
    jae     3f
    mov     %eax, %ecx
    shr     $12, %ecx
    movl    $0, kernel_page_tables(, %ecx, 8)
    lea     -4096(%eax), %ecx
    add     $CORE_STACK_SLOT, %ecx
    sub     $CORE_EXCEPTION_STACK, %ecx
    shr     $12, %ecx
    movl    $0, kernel_page_tables(, %ecx, 8)
    add     $CORE_STACK_SLOT, %eax
    jmp     2b
3:

    // CR4: PAE (bit 5) for long mode; OSFXSR (bit 9) and OSXMMEXCPT
    // (bit 10) for SSE, which Swift and clang use for copies.
    mov     %cr4, %eax
    or      $((1 << 5) | (1 << 9) | (1 << 10)), %eax
    mov     %eax, %cr4

    mov     $pml4, %eax
    mov     %eax, %cr3

    // EFER (MSR 0xC0000080): LME (bit 8) enables long mode.
    mov     $0xC0000080, %ecx
    rdmsr
    or      $(1 << 8), %eax
    wrmsr

    // CR0: PG (bit 31) turns paging on, which activates long mode. Clear EM
    // (bit 2) and set MP (bit 1) so SSE instructions run instead of trapping.
    mov     %cr0, %eax
    and     $~(1 << 2), %eax
    or      $((1 << 31) | (1 << 1)), %eax
    mov     %eax, %cr0

    lgdt    gdt_pointer
    ljmp    $0x08, $long_mode

// Writes a message straight to COM1 and stops. Swift can't run without long
// mode, so this is the only way to say why the boot stopped.
no_long_mode:
    mov     $no_long_mode_message, %esi
1:  mov     $0x3fd, %dx             // COM1 line status register
2:  in      %dx, %al
    test    $0x20, %al              // THRE: transmit holding register empty
    jz      2b
    lodsb
    test    %al, %al
    jz      3f
    mov     $0x3f8, %dx
    out     %al, %dx
    jmp     1b
3:  hlt
    jmp     3b

    .code64
long_mode:
    mov     $0x10, %ax
    mov     %ax, %ds
    mov     %ax, %es
    mov     %ax, %ss
    xor     %eax, %eax
    mov     %ax, %fs
    mov     %ax, %gs

    // Point the GS base (the IA32_GS_BASE MSR, 0xC0000101) at entry 0 of
    // core_numbers, so arch_core_number reads 0, the first core's number,
    // before any Swift runs. Loading %gs above doesn't set the base in
    // 64-bit mode, so the MSR is written after it.
    mov     $0xC0000101, %ecx
    mov     $core_numbers, %eax
    xor     %edx, %edx
    wrmsr

    // __stack_top is 16-byte aligned, so after the call pushes the return
    // address, kmain sees the alignment the SysV ABI requires.
    mov     $__stack_top, %rsp

    xor     %edi, %edi
    call    load_tss

    // Fill the IDT's first 32 entries, the CPU exceptions, with 64-bit
    // interrupt gates (Intel SDM Vol. 3A, section 6.14.1): offset bits
    // 15:0, code segment 0x08, type 0x8E (present, ring 0, interrupt gate)
    // with IST entry 1 in bits 2:0, offset bits 31:16, then offset bits
    // 63:32.
    mov     $exception_stubs, %rax
    mov     $idt, %rdi
    mov     $32, %ecx
1:  mov     %rax, %rdx
    mov     %dx, (%rdi)
    movw    $0x08, 2(%rdi)
    movw    $0x8E01, 4(%rdi)
    shr     $16, %rdx
    mov     %dx, 6(%rdi)
    shr     $16, %rdx
    mov     %edx, 8(%rdi)
    movl    $0, 12(%rdi)
    add     $16, %rax
    add     $16, %rdi
    loop    1b

    // Entries 32 to 255, the interrupts, the same way but without IST:
    // an interrupt returns to the code it interrupted, so it runs on that
    // code's stack, and an interrupt gate masks interrupts until iretq so
    // they don't nest.
    mov     $interrupt_stubs, %rax
    mov     $224, %ecx
1:  mov     %rax, %rdx
    mov     %dx, (%rdi)
    movw    $0x08, 2(%rdi)
    movw    $0x8E00, 4(%rdi)
    shr     $16, %rdx
    mov     %dx, 6(%rdi)
    shr     $16, %rdx
    mov     %edx, 8(%rdi)
    movl    $0, 12(%rdi)
    add     $16, %rax
    add     $16, %rdi
    loop    1b
    lidt    idt_pointer

    mov     %ebp, %edi              // start_info's address, zero-extended
    call    kmain                   // never returns
    jmp     arch_halt

// Where each core after the first arrives from ap_trampoline, in 64-bit
// mode with the boot map, but the trampoline's segments. It finds its
// number in Cores by looking its APIC ID up in core_hardware_ids, which
// the first core filled in before starting it, sets up the GS base, its
// stack, its TSS, and the IDT the first core built, and calls core_main.
ap_long_mode:
    mov     $0x10, %ax
    mov     %ax, %ds
    mov     %ax, %es
    mov     %ax, %ss
    xor     %eax, %eax
    mov     %ax, %fs
    mov     %ax, %gs

    // The initial APIC ID, CPUID leaf 1's EBX bits 31:24, as in
    // arch_core_hardware_id. A core that isn't in the table halts: no
    // number means no stack to report it on.
    mov     $1, %eax
    cpuid
    shr     $24, %ebx
    xor     %r12d, %r12d
1:  cmp     $CORE_CAPACITY, %r12d
    jae     arch_halt
    cmp     core_hardware_ids(, %r12, 8), %rbx
    je      2f
    inc     %r12d
    jmp     1b

    // The GS base, at its entry in core_numbers, as for the first core.
2:  lea     core_numbers(, %r12, 8), %rax
    mov     %rax, %rdx
    shr     $32, %rdx
    mov     $0xC0000101, %ecx
    wrmsr

    // The stack top: __core_stacks + n * CORE_STACK_SLOT, less the
    // exception stack and its guard page (linker.ld). 16-byte aligned,
    // as for kmain.
    imul    $CORE_STACK_SLOT, %r12, %rsp
    add     $__core_stacks, %rsp
    sub     $CORE_EXCEPTION_STACK, %rsp
    sub     $4096, %rsp

    mov     %r12, %rdi
    call    load_tss
    lidt    idt_pointer

    mov     %r12, %rdi
    call    core_main               // never returns
    jmp     arch_halt

// load_tss: sets up core rdi's TSS and its descriptor in the GDT, and
// loads it. Uses rax, rcx, rdx, rsi, and r8.
//
// The CPU pushes an exception's frame before any handler runs, so a fault
// with a bad stack pointer would fault again while pushing, and end in a
// triple fault. Interrupt stack table entry 1 in the TSS gives every
// exception a known stack instead (Intel SDM Vol. 3A, section 6.14.5): the
// first core's exception stack, or core n's in the core stacks. The TSS is
// in .bss, already zero, and an I/O map base of 104, its size, means it
// has no I/O permission bitmap.
load_tss:
    mov     %rdi, %rsi
    shl     $7, %rsi                // TSS_STRIDE
    add     $tss, %rsi
    mov     $__exception_stack_top, %rax
    test    %rdi, %rdi
    jz      1f
    imul    $CORE_STACK_SLOT, %rdi, %rax
    add     $__core_stacks, %rax
1:  mov     %rax, TSS_IST1(%rsi)
    movw    $TSS_SIZE, TSS_IO_MAP_BASE(%rsi)

    // The TSS descriptor (Intel SDM Vol. 3A, section 8.2.3) splits the
    // TSS's address across its 16 bytes, so build it here: limit bits
    // 15:0 (the size minus 1), base bits 23:0, type 0x89 (present, ring 0,
    // available 64-bit TSS), base bits 31:24, then base bits 63:32 in the
    // second 8 bytes.
    mov     %esi, %edx
    and     $0xFFFFFF, %edx
    shl     $16, %rdx
    or      $(TSS_SIZE - 1), %rdx
    mov     %rsi, %rcx
    shr     $24, %rcx
    and     $0xFF, %ecx
    shl     $56, %rcx
    or      %rcx, %rdx
    movabs  $(0x89 << 40), %rcx
    or      %rcx, %rdx
    mov     %rdi, %r8
    shl     $4, %r8
    mov     %rdx, gdt_tss(%r8)
    mov     %rsi, %rdx
    shr     $32, %rdx
    mov     %rdx, gdt_tss + 8(%r8)
    lea     0x18(%r8), %eax
    ltr     %ax
    ret

    .text

// One 16-byte stub per exception vector, so stub n is at
// exception_stubs + 16 * n. The CPU pushes an error code for some vectors
// only (Intel SDM Vol. 3A, table 6-1); the others push 0 so every frame
// has the same layout.
    .macro  exception_stub vector, has_error_code
    .balign 16
    .if     \has_error_code == 0
    push    $0
    .endif
    push    $\vector
    jmp     exception_common
    .endm

    .balign 16
exception_stubs:
    exception_stub 0, 0
    exception_stub 1, 0
    exception_stub 2, 0
    exception_stub 3, 0
    exception_stub 4, 0
    exception_stub 5, 0
    exception_stub 6, 0
    exception_stub 7, 0
    exception_stub 8, 1
    exception_stub 9, 0
    exception_stub 10, 1
    exception_stub 11, 1
    exception_stub 12, 1
    exception_stub 13, 1
    exception_stub 14, 1
    exception_stub 15, 0
    exception_stub 16, 0
    exception_stub 17, 1
    exception_stub 18, 0
    exception_stub 19, 0
    exception_stub 20, 0
    exception_stub 21, 1
    exception_stub 22, 0
    exception_stub 23, 0
    exception_stub 24, 0
    exception_stub 25, 0
    exception_stub 26, 0
    exception_stub 27, 0
    exception_stub 28, 0
    exception_stub 29, 1
    exception_stub 30, 1
    exception_stub 31, 0

// The CPU has moved to the exception stack, through IST entry 1, and the
// stack now holds the vector, the error code, then the CPU's frame, which
// starts with RIP. Hand them, with CR2, to arch_exception in
// Exceptions.swift, from the top of the exception stack so it starts
// 16-byte aligned. An exception during that call starts over from the top
// too, which is safe because nothing returns, so no registers are saved.
//
// This core's exception stack is its TSS's IST1, found from its number at
// %gs:0, which the GS base points at.
exception_common:
    mov     (%rsp), %rdi
    mov     8(%rsp), %rsi
    mov     16(%rsp), %rdx
    mov     %cr2, %rcx
    mov     %gs:0, %rax
    shl     $7, %rax                // TSS_STRIDE
    mov     tss + TSS_IST1(%rax), %rsp
    call    arch_exception          // never returns
    jmp     arch_halt

// One 16-byte stub per interrupt vector from 32 to 255, so the stub for
// vector n is at interrupt_stubs + 16 * (n - 32). Each pushes its vector.
    .balign 16
interrupt_stubs:
    .irp    high, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
    .irp    low, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
    .balign 16
    pushq   $(\high * 16 + \low)
    jmp     interrupt_common
    .endr
    .endr

// The stack holds the vector, then the CPU's frame. Save every register
// the SysV ABI lets arch_interrupt change: the nine caller-saved
// general-purpose registers, and the x87 and SSE state with fxsave, since
// every XMM register is caller-saved and Swift copies through them. In
// 64-bit mode the CPU aligns the stack to 16 bytes before pushing its
// five-word frame, so after the vector and nine registers, 520 more bytes
// leave fxsave's 512-byte area 16-byte aligned, and the call aligned.
    .equ    FXSAVE_SPACE, 520
interrupt_common:
    push    %rax
    push    %rcx
    push    %rdx
    push    %rsi
    push    %rdi
    push    %r8
    push    %r9
    push    %r10
    push    %r11
    sub     $FXSAVE_SPACE, %rsp
    fxsave  (%rsp)
    cld                             // the ABI expects the direction flag clear
    mov     FXSAVE_SPACE + 9 * 8(%rsp), %rdi
    call    arch_interrupt
    fxrstor (%rsp)
    add     $FXSAVE_SPACE, %rsp
    pop     %r11
    pop     %r10
    pop     %r9
    pop     %r8
    pop     %rdi
    pop     %rsi
    pop     %rdx
    pop     %rcx
    pop     %rax
    add     $8, %rsp                // the vector
    iretq

// void arch_page_tables_changed(void): reload CR3, which flushes the
// paging-structure caches, so entries Swift added are used. A not-present
// entry is never cached in the TLB (Intel SDM Vol. 3A, section 4.10.2.3),
// so this is caution rather than a requirement.
    .global arch_page_tables_changed
arch_page_tables_changed:
    mov     %cr3, %rax
    mov     %rax, %cr3
    ret

// void arch_halt(void): disable interrupts and stop this core for good.
    .global arch_halt
arch_halt:
    cli
1:  hlt
    jmp     1b

// void fault_on_stack(uintptr_t stack_pointer): move the stack to
// stack_pointer and push to it, for the BadStack suite. Only test kernels
// call it, and --gc-sections drops it from the kernel.
    .section .text.fault_on_stack, "ax"
    .global fault_on_stack
fault_on_stack:
    mov     %rdi, %rsp
    push    %rax
    jmp     arch_halt

// void scramble_caller_saved_registers(void): overwrite every register the
// SysV ABI lets a function change: rax, rcx, rdx, rsi, rdi, r8 to r11, and
// xmm0 to xmm15. Test kernels call it at the start of every interrupt, so
// a register the interrupt path forgot to save is always lost, not only
// when the handler happens to use it. --gc-sections drops it from the
// kernel.
    .section .text.scramble_caller_saved_registers, "ax"
    .global scramble_caller_saved_registers
scramble_caller_saved_registers:
    movabs  $0x5A5A5A5A5A5A5A5A, %rax
    .irp    n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
    movq    %rax, %xmm\n
    punpcklqdq %xmm\n, %xmm\n
    .endr
    .irp    reg, rcx, rdx, rsi, rdi, r8, r9, r10, r11
    mov     %rax, %\reg
    .endr
    ret

// uint64_t registers_survive_interrupts(uint64_t iterations): fill every
// general-purpose register but rcx and rsp, and both halves of xmm0 to
// xmm15, with patterns, count rcx down from iterations, then return 1 if
// every one still holds its pattern, or 0 if not, for the Timer suite.
// Ticks arrive during the count, so a register the interrupt path forgot
// to save shows up here. Only test kernels call it, and --gc-sections
// drops it from the kernel.
    .macro  fill_register reg, n
    movabs  $(0xA500000000000000 + \n), %\reg
    .endm
    .macro  check_register reg, n
    movabs  $(0xA500000000000000 + \n), %rcx
    cmp     %rcx, %\reg
    jne     2f
    .endm

    .section .text.registers_survive_interrupts, "ax"
    .global registers_survive_interrupts
registers_survive_interrupts:
    push    %rbx
    push    %rbp
    push    %r12
    push    %r13
    push    %r14
    push    %r15
    mov     %rdi, %rcx
    .irp    n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
    mov     $(0x100 + \n), %eax
    movq    %rax, %xmm\n
    punpcklqdq %xmm\n, %xmm\n
    .endr
    fill_register rax, 1
    fill_register rbx, 2
    fill_register rdx, 3
    fill_register rsi, 4
    fill_register rdi, 5
    fill_register rbp, 6
    fill_register r8, 8
    fill_register r9, 9
    fill_register r10, 10
    fill_register r11, 11
    fill_register r12, 12
    fill_register r13, 13
    fill_register r14, 14
    fill_register r15, 15
1:  dec     %rcx
    jnz     1b
    check_register rax, 1
    check_register rbx, 2
    check_register rdx, 3
    check_register rsi, 4
    check_register rdi, 5
    check_register rbp, 6
    check_register r8, 8
    check_register r9, 9
    check_register r10, 10
    check_register r11, 11
    check_register r12, 12
    check_register r13, 13
    check_register r14, 14
    check_register r15, 15
    .irp    n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
    movq    %xmm\n, %rcx
    cmp     $(0x100 + \n), %rcx
    jne     2f
    pshufd  $0x4E, %xmm\n, %xmm\n
    movq    %xmm\n, %rcx
    cmp     $(0x100 + \n), %rcx
    jne     2f
    .endr
    mov     $1, %eax
    jmp     3f
2:  xor     %eax, %eax
3:  pop     %r15
    pop     %r14
    pop     %r13
    pop     %r12
    pop     %rbp
    pop     %rbx
    ret

// The frame a thread that isn't running keeps at the top of its stack:
// everything the SysV ABI says a function must keep, which is rbx, rbp,
// r12 to r15, MXCSR's and the x87 control word's mode bits, and the
// return address, where arch_switch_threads returns to when the thread
// runs again.
//
//   0: MXCSR (4 bytes), x87 control word (2 bytes)   8: r15   16: r14
//   24: r13   32: r12   40: rbx   48: rbp   56: return address
    .equ    SWITCH_FRAME, 64

// void arch_switch_threads(uintptr_t *save_stack_pointer,
//                          uintptr_t next_stack_pointer): push the frame,
// store the stack pointer at save_stack_pointer, move to
// next_stack_pointer, pop that thread's frame, and return into it. Call it
// with interrupts disabled. Registers a function may change are already
// saved by the caller, as for any call.
    .section .text.arch_switch_threads, "ax"
    .global arch_switch_threads
arch_switch_threads:
    push    %rbp
    push    %rbx
    push    %r12
    push    %r13
    push    %r14
    push    %r15
    sub     $8, %rsp
    stmxcsr (%rsp)
    fnstcw  4(%rsp)
    mov     %rsp, (%rdi)

    mov     %rsi, %rsp
    ldmxcsr (%rsp)
    fldcw   4(%rsp)
    add     $8, %rsp
    pop     %r15
    pop     %r14
    pop     %r13
    pop     %r12
    pop     %rbx
    pop     %rbp
    ret

// uintptr_t arch_prepare_thread_stack(uintptr_t stack_top): build a frame
// under stack_top for a thread that hasn't run, with every register zero,
// this thread's MXCSR and x87 control word, and thread_start as the
// return address, and return the stack pointer for arch_switch_threads to
// move to. stack_top must be 16-byte aligned.
    .section .text.arch_prepare_thread_stack, "ax"
    .global arch_prepare_thread_stack
arch_prepare_thread_stack:
    lea     -SWITCH_FRAME(%rdi), %rax
    movq    $0, (%rax)
    stmxcsr (%rax)
    fnstcw  4(%rax)
    .irp    offset, 8, 16, 24, 32, 40, 48
    movq    $0, \offset(%rax)
    .endr
    lea     thread_start(%rip), %rcx
    mov     %rcx, 56(%rax)
    ret

// Where a new thread's first switch returns to, on its own stack, with
// rsp at the stack's top, so 16-byte aligned for the call. rbp is zero,
// so a backtrace stops here. thread_entry, in Threads.swift, runs the
// thread and never returns.
    .section .text.thread_start, "ax"
thread_start:
    call    thread_entry
    jmp     arch_halt

// uint64_t registers_survive_switch(uint64_t pattern, void (*yield)(void)):
// fill rbx, rbp, and r12 to r15 with pattern plus the register's number,
// set the rounding control in MXCSR (bits 14:13) and the x87 control word
// (bits 11:10) to pattern's low two bits, call yield, and return 1 if
// every one still holds what it was given, or 0 if not, for the Threads
// suite. MXCSR and the control word are put back before returning. Only
// test kernels call it, and --gc-sections drops it from the kernel.
//
// Its frame: 0: pattern   8: MXCSR to restore   12: control word to
// restore   16: scratch MXCSR   20: scratch control word
    .section .text.registers_survive_switch, "ax"
    .global registers_survive_switch
registers_survive_switch:
    push    %rbx
    push    %rbp
    push    %r12
    push    %r13
    push    %r14
    push    %r15
    sub     $24, %rsp
    mov     %rdi, (%rsp)
    stmxcsr 8(%rsp)
    fnstcw  12(%rsp)
    mov     %edi, %ecx
    and     $3, %ecx
    mov     8(%rsp), %eax
    and     $~(3 << 13), %eax
    mov     %ecx, %edx
    shl     $13, %edx
    or      %edx, %eax
    mov     %eax, 16(%rsp)
    ldmxcsr 16(%rsp)
    movzwl  12(%rsp), %eax
    and     $~(3 << 10), %eax
    mov     %ecx, %edx
    shl     $10, %edx
    or      %edx, %eax
    mov     %ax, 20(%rsp)
    fldcw   20(%rsp)
    lea     1(%rdi), %rbx
    lea     2(%rdi), %rbp
    lea     12(%rdi), %r12
    lea     13(%rdi), %r13
    lea     14(%rdi), %r14
    lea     15(%rdi), %r15
    call    *%rsi
    mov     (%rsp), %rdi
    lea     1(%rdi), %rax
    cmp     %rax, %rbx
    jne     2f
    lea     2(%rdi), %rax
    cmp     %rax, %rbp
    jne     2f
    lea     12(%rdi), %rax
    cmp     %rax, %r12
    jne     2f
    lea     13(%rdi), %rax
    cmp     %rax, %r13
    jne     2f
    lea     14(%rdi), %rax
    cmp     %rax, %r14
    jne     2f
    lea     15(%rdi), %rax
    cmp     %rax, %r15
    jne     2f
    mov     %edi, %ecx
    and     $3, %ecx
    stmxcsr 16(%rsp)
    mov     16(%rsp), %eax
    shr     $13, %eax
    and     $3, %eax
    cmp     %ecx, %eax
    jne     2f
    fnstcw  20(%rsp)
    movzwl  20(%rsp), %eax
    shr     $10, %eax
    and     $3, %eax
    cmp     %ecx, %eax
    jne     2f
    mov     $1, %eax
    jmp     3f
2:  xor     %eax, %eax
3:  ldmxcsr 8(%rsp)
    fldcw   12(%rsp)
    add     $24, %rsp
    pop     %r15
    pop     %r14
    pop     %r13
    pop     %r12
    pop     %rbp
    pop     %rbx
    ret

// The real-mode code a core after the first starts in, which
// Platform.startCore copies to AP_TRAMPOLINE, so every address in it is
// written as its offset from ap_trampoline plus AP_TRAMPOLINE. The startup
// IPI starts the core here in real mode, with CS at AP_TRAMPOLINE / 16 and
// IP at 0. It goes straight to 64-bit mode, as _start does from protected
// mode: the same CR4, the boot map, EFER.LME, then protection and paging
// in one write to CR0, and a far jump into the kernel's 64-bit code
// segment, which leaves compatibility mode for 64-bit mode.
    .section .rodata.ap_trampoline, "a"
    .code16
    .global ap_trampoline, ap_trampoline_end
ap_trampoline:
    cli
    cld
    xor     %ax, %ax
    mov     %ax, %ds
    lgdtl   (ap_gdt_pointer - ap_trampoline + AP_TRAMPOLINE)

    mov     %cr4, %eax
    or      $((1 << 5) | (1 << 9) | (1 << 10)), %eax
    mov     %eax, %cr4

    mov     $pml4, %eax
    mov     %eax, %cr3

    mov     $0xC0000080, %ecx
    rdmsr
    or      $(1 << 8), %eax
    wrmsr

    // CR0: PE (bit 0) and PG (bit 31), with MP set and EM clear as in
    // _start.
    mov     %cr0, %eax
    and     $~(1 << 2), %eax
    or      $((1 << 31) | (1 << 1) | (1 << 0)), %eax
    mov     %eax, %cr0

    ljmpl   $0x08, $ap_long_mode

    .balign 4
ap_gdt_pointer:
    .word   gdt_end - gdt - 1
    .long   gdt
ap_trampoline_end:
    .code64

    .section .rodata
no_long_mode_message:
    .asciz  "KERNEL PANIC: This CPU doesn't support 64-bit long mode.\r\n"

// Code segment 0x08 is 64-bit (L, bit 53) and data segment 0x10 is
// writable data. Long mode ignores their base and limit. Each core's TSS
// descriptor, from 0x18, takes two entries, which load_tss fills in; ltr
// marks it busy, so the GDT is in .data.
    .section .data
    .balign 8
gdt:
    .quad   0
    .quad   0x00AF9A000000FFFF
    .quad   0x00CF92000000FFFF
gdt_tss:
    .fill   2 * CORE_CAPACITY, 8, 0
gdt_end:

    .section .rodata

gdt_pointer:
    .word   gdt_end - gdt - 1
    .long   gdt

idt_pointer:
    .word   256 * 16 - 1
    .quad   idt

    .section .bss
    .balign 4096
pml4:
    .skip   4096
// The page directory pointer table under PML4 entry 0, covering the first
// 512 GiB. Paging.swift adds page directories to it.
    .global boot_page_table
boot_page_table:
    .skip   4096
page_directory:
    .skip   4096
// 4 KiB pages for the first 4 MiB, which hold the kernel and its stacks.
kernel_page_tables:
    .skip   2 * 4096

// Page directories for Paging.swift, one for each GiB mapped beyond the
// first, up to Platform.memoryLimit of 16 GiB. The local APIC's GiB shares
// one with any RAM in it.
    .balign 4096
    .global page_table_pool, page_table_pool_end
page_table_pool:
    .skip   15 * 4096
page_table_pool_end:
idt:
    .skip   256 * 16
    .balign 16
tss:
    .skip   TSS_STRIDE * CORE_CAPACITY
