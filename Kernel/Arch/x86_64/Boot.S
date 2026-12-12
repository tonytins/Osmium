// Entry point and the few routines Swift can't express on x86_64.
//
// QEMU boots the kernel through PVH: it reads the entry point from the
// .note.Xen note below and jumps there in 32-bit protected mode, with
// paging off, flat segments, and no stack (PVH boot ABI, in Xen's
// docs/misc/pvh.pandoc). _start checks for long mode, builds page tables,
// switches to 64-bit mode, and calls kmain.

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
    mov     $pdpt, %eax
    or      $0x3, %eax
    mov     %eax, pml4
    mov     $page_directory, %eax
    or      $0x3, %eax
    mov     %eax, pdpt
    mov     $page_directory, %edi
    mov     $0x83, %eax
    mov     $512, %ecx
1:  mov     %eax, (%edi)
    add     $0x200000, %eax
    add     $8, %edi
    loop    1b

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

    // __stack_top is 16-byte aligned, so after the call pushes the return
    // address, kmain sees the alignment the SysV ABI requires.
    mov     $__stack_top, %rsp
    call    kmain                   // never returns
    jmp     arch_halt

    .text

// void arch_halt(void): disable interrupts and stop this core for good.
    .global arch_halt
arch_halt:
    cli
1:  hlt
    jmp     1b

    .section .rodata
no_long_mode_message:
    .asciz  "KERNEL PANIC: This CPU doesn't support 64-bit long mode.\r\n"

// Code segment 0x08 is 64-bit (L, bit 53) and data segment 0x10 is
// writable data. Long mode ignores their base and limit.
    .balign 8
gdt:
    .quad   0
    .quad   0x00AF9A000000FFFF
    .quad   0x00CF92000000FFFF
gdt_end:

gdt_pointer:
    .word   gdt_end - gdt - 1
    .long   gdt

    .section .bss
    .balign 4096
pml4:
    .skip   4096
pdpt:
    .skip   4096
page_directory:
    .skip   4096
