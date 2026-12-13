// Each core's number, at an address that never moves, for the GS base on
// x86_64 to point at (Bridge.h, arch_core_number). aarch64 keeps its number
// in TPIDR_EL1 instead, so it never reads these.
#include "Bridge.h"

uint64_t core_numbers[CORE_CAPACITY] = {0, 1, 2, 3, 4, 5, 6, 7};
