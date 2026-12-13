// Storage the thread switch needs at an address that never moves, which
// Swift can't promise for its own globals: arch_switch_threads writes a
// thread's stack pointer here while the thread is away.
#include "Bridge.h"

uintptr_t thread_stack_pointers[THREAD_TABLE_CAPACITY];
