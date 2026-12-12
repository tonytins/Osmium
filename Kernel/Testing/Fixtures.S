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

// Room for a test to copy a fixture into and change it.
    .section .bss.fixture_scratch, "aw", %nobits
    .balign 8
    .global fixture_scratch
fixture_scratch:
    .space  16384
    .global fixture_scratch_end
fixture_scratch_end:
