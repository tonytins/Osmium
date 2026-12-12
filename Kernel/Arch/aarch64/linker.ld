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
       on aarch64, so the switch is safe from the first instruction. */
    .stack (NOLOAD) : ALIGN(16) {
        . += 64K;
        __stack_top = .;
        . += 16K;
        __exception_stack_top = .;
    }

    __kernel_end = .;
    /* The Image header's image_size: how much memory the loader must leave
       free for the kernel, .bss and stacks included. */
    __kernel_size = __kernel_end - __kernel_start;

    /* The boot map in Boot.S maps only the first 1 GiB of RAM as memory. */
    ASSERT(__kernel_end <= 0x80000000, "The kernel doesn't fit in the first 1 GiB of RAM, which Boot.S maps.")

    /DISCARD/ : {
        *(.comment)
        *(.swift_modhash)
    }
}
