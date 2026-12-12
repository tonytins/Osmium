/*
 * Memory layout for QEMU's virt machine. RAM starts at 0x40000000, and QEMU
 * puts the device tree at the start of RAM when it loads an ELF kernel, so
 * the kernel starts 512 KiB in, at the same offset Linux uses.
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

    /DISCARD/ : {
        *(.comment)
        *(.swift_modhash)
    }
}
