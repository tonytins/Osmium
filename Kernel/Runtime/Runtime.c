// C library functions that compiled Swift and C call on their own, for
// copies and zeroing. -fno-builtin keeps clang from turning these loops
// back into calls to themselves.
#include "Bridge.h"

void *memset(void *destination, int value, size_t count) {
    uint8_t *d = destination;
    while (count--) {
        *d++ = (uint8_t)value;
    }
    return destination;
}

void *memcpy(void *restrict destination, const void *restrict source, size_t count) {
    uint8_t *d = destination;
    const uint8_t *s = source;
    while (count--) {
        *d++ = *s++;
    }
    return destination;
}

void *memmove(void *destination, const void *source, size_t count) {
    uint8_t *d = destination;
    const uint8_t *s = source;
    if (d < s) {
        while (count--) {
            *d++ = *s++;
        }
    } else {
        d += count;
        s += count;
        while (count--) {
            *--d = *--s;
        }
    }
    return destination;
}

int memcmp(const void *left, const void *right, size_t count) {
    const uint8_t *l = left;
    const uint8_t *r = right;
    for (; count; count--, l++, r++) {
        if (*l != *r) {
            return *l < *r ? -1 : 1;
        }
    }
    return 0;
}

// Fills `buffer` with bytes for Swift's hashing, which seeds Dictionary and
// Set with it. They aren't random: the same sequence every boot, from
// SplitMix64 (Steele, Lea, and Flood, "Fast splittable pseudorandom number
// generators", 2014) with a fixed seed. Nothing feeds the kernel untrusted
// input yet, so a predictable seed costs nothing, and it makes the order of
// a Dictionary the same on every run.
void arc4random_buf(void *buffer, size_t count) {
    static uint64_t state = 0x4F736D69756D2121; // "Osmium!!"
    uint8_t *bytes = buffer;
    while (count > 0) {
        state += 0x9E3779B97F4A7C15;
        uint64_t value = state;
        value = (value ^ (value >> 30)) * 0xBF58476D1CE4E5B9;
        value = (value ^ (value >> 27)) * 0x94D049BB133111EB;
        value ^= value >> 31;
        for (int i = 0; i < 8 && count > 0; i++, count--) {
            *bytes++ = (uint8_t)(value >> (i * 8));
        }
    }
}

// The smallest whole number not less than `x`. Swift's Dictionary calls it
// on x86_64 to size its storage. Without SSE4.1's roundsd, it goes through
// a 64-bit integer, which holds every double below 2^52 exactly; anything
// larger, infinity, and NaN are whole already or have no answer, and come
// back unchanged.
double ceil(double x) {
    const double limit = 4503599627370496.0; // 2^52
    if (!(x > -limit && x < limit)) {
        return x;
    }
    double whole = (double)(int64_t)x;
    if (whole < x) {
        whole += 1.0;
    }
    // ceil(-0.5) is -0.0, keeping the sign of x.
    return __builtin_copysign(whole, x);
}
