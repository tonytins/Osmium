/*
 * Memory layout for QEMU's q35 machine. The kernel loads at 1 MiB, above
 * the BIOS and legacy device areas, and runs at the same physical and
 * virtual addresses: Boot.S identity-maps the first 1 GiB.
 */
ENTRY(_start)

SECTIONS
{
    . = 0x100000;
    __kernel_start = .;

    /* QEMU finds the PVH entry point in this note (see Boot.S). */
    .note.Xen : {
        KEEP(*(.note.Xen))
    }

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

    /* Boot.S zeroes this 4 bytes at a time and puts the page tables here. */
    .bss (NOLOAD) : ALIGN(4096) {
        __bss_start = .;
        *(.bss .bss.* COMMON)
        . = ALIGN(16);
        __bss_end = .;
    }

    /* Exception handlers switch to their own stack, so a fault caused by
       a bad stack pointer can still be reported. The CPU moves there before
       pushing an exception's frame (IST entry 1 in Boot.S's TSS). Under each stack is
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

    __kernel_end = .;

    /* Boot.S maps the first 4 MiB in 4 KiB pages, to leave the guard
       pages out, and the rest of the first 1 GiB in 2 MiB pages. */
    ASSERT(__kernel_end <= 0x400000, "The kernel doesn't fit in the first 4 MiB, which Boot.S maps in 4 KiB pages.")

    /DISCARD/ : {
        *(.comment)
        *(.swift_modhash)
    }
}
