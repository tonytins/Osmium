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

    /* The CPU moves to the exception stack before pushing an exception's
       frame (IST entry 1 in Boot.S's TSS), so a fault caused by a bad
       stack pointer can still be reported. */
    .stack (NOLOAD) : ALIGN(16) {
        . += 64K;
        __stack_top = .;
        . += 16K;
        __exception_stack_top = .;
    }

    __kernel_end = .;

    /DISCARD/ : {
        *(.comment)
        *(.swift_modhash)
    }
}
