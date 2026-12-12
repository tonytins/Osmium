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

    /* Exception handlers switch to their own stack once they start, so
       the report doesn't run on the stack that faulted. The CPU still
       pushes its frame on the old stack first; if that stack is unusable,
       the result is a triple fault until the IDT uses IST stacks. */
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
