// Test fixtures for suites to read. Each is in its own section, so a test
// kernel that doesn't use it drops it at link time.

// QEMU's device tree for `-M virt -cpu cortex-a72 -m 128M`, dumped by
// QEMU 11.1 with -M virt,dumpdtb=virt.dtb and packed with
// `dtc -I dtb -O dtb`, which drops the 1 MiB of free space QEMU leaves.
    .section .rodata.fixture_virt_dtb, "a"
    .balign 8
    .global fixture_virt_dtb
fixture_virt_dtb:
    .incbin "Kernel/Testing/Fixtures/virt.dtb"
    .global fixture_virt_dtb_end
fixture_virt_dtb_end:

// A device tree with a /memreserve/ entry and /reserved-memory children,
// compiled by dtc from Fixtures/reserved.dts.
    .section .rodata.fixture_reserved_dtb, "a"
    .balign 8
    .global fixture_reserved_dtb
fixture_reserved_dtb:
    .incbin "Kernel/Testing/Fixtures/reserved.dtb"
    .global fixture_reserved_dtb_end
fixture_reserved_dtb_end:

// A device tree whose UARTs describe their interrupts in different ways,
// compiled by dtc from Fixtures/interrupts.dts.
    .section .rodata.fixture_interrupts_dtb, "a"
    .balign 8
    .global fixture_interrupts_dtb
fixture_interrupts_dtb:
    .incbin "Kernel/Testing/Fixtures/interrupts.dtb"
    .global fixture_interrupts_dtb_end
fixture_interrupts_dtb_end:

// A device tree whose /cpus lists nine usable cores and one disabled,
// compiled by dtc from Fixtures/cores.dts.
    .section .rodata.fixture_cores_dtb, "a"
    .balign 8
    .global fixture_cores_dtb
fixture_cores_dtb:
    .incbin "Kernel/Testing/Fixtures/cores.dtb"
    .global fixture_cores_dtb_end
fixture_cores_dtb_end:

// QEMU's PVH start_info and memory map for `-M q35 -m 128M`, read with
// lldb at kmain from QEMU 11.1, where start_info was at 0x1580 and its nine
// entries at 0x15c8. Every field is as QEMU wrote it, except memmap_paddr,
// which points to the copy here. Layouts are from Xen's
// public/arch-x86/hvm/start_info.h.
    .section .rodata.fixture_pvh_start_info, "a"
    .balign 8
    .global fixture_pvh_start_info
fixture_pvh_start_info:
    .long   0x336ec578              // magic
    .long   1                       // version
    .long   0                       // flags
    .long   0                       // nr_modules
    .quad   0                       // modlist_paddr
    .quad   0x560                   // cmdline_paddr
    .quad   0                       // rsdp_paddr
    .quad   fixture_pvh_memmap      // memmap_paddr
    .long   9                       // memmap_entries
    .long   0                       // reserved
// hvm_memmap_table_entry: addr, size, type (1 is RAM, 2 reserved), reserved.
fixture_pvh_memmap:
    .quad   0x0, 0x9fc00
    .long   1, 0
    .quad   0x9fc00, 0x400
    .long   2, 0
    .quad   0xf0000, 0x10000
    .long   2, 0
    .quad   0x100000, 0x7edf000
    .long   1, 0
    .quad   0x7fdf000, 0x21000
    .long   2, 0
    .quad   0xb0000000, 0x10000000
    .long   2, 0
    .quad   0xfed1c000, 0x4000
    .long   2, 0
    .quad   0xfffc0000, 0x40000
    .long   2, 0
    .quad   0xfd00000000, 0x300000000
    .long   2, 0
    .global fixture_pvh_start_info_end
fixture_pvh_start_info_end:

// Room for a test to copy a fixture into and change it.
    .section .bss.fixture_scratch, "aw", %nobits
    .balign 8
    .global fixture_scratch
fixture_scratch:
    .space  16384
    .global fixture_scratch_end
fixture_scratch_end:
