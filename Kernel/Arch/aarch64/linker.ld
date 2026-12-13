/*
 * Memory layout for QEMU's virt machine. RAM starts at 0x40000000, and the
 * kernel starts 512 KiB in, at the text_offset its Image header in Boot.S
 * asks for. QEMU puts its device tree further up in RAM and passes its
 * address in x0.
 */
ENTRY(_start)

SECTIONS
{
    . = 0x40080000;
    __kernel_start = .;

    .text : {
        KEEP(*(.text.boot))
        *(.text .text.*)
    }

    .rodata : ALIGN(16) {
        *(.rodata .rodata.*)
    }

    .data : ALIGN(16) {
        *(.data .data.*)
    }

    /* Boot.S zeroes this 8 bytes at a time, so both ends are aligned. */
    .bss (NOLOAD) : ALIGN(16) {
        __bss_start = .;
        *(.bss .bss.* COMMON)
        . = ALIGN(16);
        __bss_end = .;
    }

    /* Exception handlers switch to their own stack, so a fault caused by
       a bad stack pointer can still be reported. The CPU pushes nothing
       on aarch64, so the switch is safe from the first instruction. Under each stack is
       a 4 KiB guard page that Boot.S leaves unmapped, so running off the
       end of a stack faults instead of writing over what's below. */
    .stack (NOLOAD) : ALIGN(4096) {
        __stack_guard = .;
        . += 4K;
        . += 64K;
        __stack_top = .;
        __exception_stack_guard = .;
        . += 4K;
        . += 16K;
        __exception_stack_top = .;
    }

    /* Every thread but the boot thread runs on a stack from this pool:
       THREAD_STACK_COUNT slots of THREAD_STACK_SLOT bytes, each a 4 KiB
       guard page that Boot.S leaves unmapped, then the stack above it.
       Kernel/Core/Stacks.swift reads the layout from these symbols. */
    THREAD_STACK_COUNT = 32;
    THREAD_STACK_SLOT = 4K + 32K;
    .thread_stacks (NOLOAD) : ALIGN(4096) {
        __thread_stacks = .;
        . += THREAD_STACK_COUNT * THREAD_STACK_SLOT;
        __thread_stacks_end = .;
    }

    /* Each core but the first starts on its own stacks: CORE_STACK_SLOT
       bytes per core from core 1, each a guard page, the core's stack,
       another guard page, and its exception stack. Boot.S leaves both
       guard pages unmapped. Core n's stack top is __core_stacks +
       n * CORE_STACK_SLOT - CORE_EXCEPTION_STACK - 4K, and its exception
       stack's is __core_stacks + n * CORE_STACK_SLOT. CORE_CAPACITY in
       Bridge.h must be 8. */
    CORE_EXCEPTION_STACK = 16K;
    CORE_STACK_SLOT = 4K + 16K + 4K + CORE_EXCEPTION_STACK;
    .core_stacks (NOLOAD) : ALIGN(4096) {
        __core_stacks = .;
        . += 7 * CORE_STACK_SLOT;
        __core_stacks_end = .;
    }

    __kernel_end = .;
    /* The Image header's image_size: how much memory the loader must leave
       free for the kernel, .bss and stacks included. */
    __kernel_size = __kernel_end - __kernel_start;

    /* Boot.S maps the first 4 MiB of RAM in 4 KiB pages, to leave the
       guard pages out, and the rest of the first 1 GiB in 2 MiB blocks. */
    ASSERT(__kernel_end <= 0x40400000, "The kernel doesn't fit in the first 4 MiB of RAM, which Boot.S maps in 4 KiB pages.")

    /DISCARD/ : {
        *(.comment)
        *(.swift_modhash)
    }
}
