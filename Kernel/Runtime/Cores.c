// Per-core storage at addresses that never move. x86_64's GS base points
// at a core's entry in core_numbers, so reading %gs:0 gives its number
// (Bridge.h, arch_core_number); aarch64 keeps its number in TPIDR_EL1
// instead. Boot.S on x86_64 searches core_hardware_ids for a starting
// core's number, and each core counts its own timer ticks in core_ticks.
#include "Bridge.h"

uint64_t core_numbers[CORE_CAPACITY] = {0, 1, 2, 3, 4, 5, 6, 7};
uint64_t core_hardware_ids[CORE_CAPACITY];
volatile uint64_t core_ticks[CORE_CAPACITY];
