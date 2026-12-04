/* Tier-local memcpy / memset / memmove for Manta's universal x86-64 binary.
 *
 * Compiled once per universal tier with `-O3 -fno-builtin -mcpu=<tier>` and
 * placed into that tier's `.mt_<tier>` section so AVX2/PEXT tiers never fall
 * back to the shared baseline SSE2 `compiler_rt` implementations in `.text`.
 *
 * Uses branch-minimal overlapping power-of-two loads/stores for small/medium
 * buffers (0..63 bytes) and unaligned 32-byte AVX2 (or 16-byte SSE2 on
 * `base`/`sse42`) loops for larger buffers, matching compiler-rt throughput.
 */

#include <stddef.h>
#include <stdint.h>

typedef uint16_t u16u __attribute__((aligned(1)));
typedef uint32_t u32u __attribute__((aligned(1)));
typedef uint64_t u64u __attribute__((aligned(1)));
typedef unsigned char v16u __attribute__((vector_size(16), aligned(1)));
#ifdef __AVX2__
typedef unsigned char v32u __attribute__((vector_size(32), aligned(1)));
#endif

static inline void copy_small(unsigned char *d, const unsigned char *s, size_t n) {
    if (n <= 3) {
        if (n == 0) return;
        d[0] = s[0];
        d[n >> 1] = s[n >> 1];
        d[n - 1] = s[n - 1];
        return;
    }
    if (n <= 7) {
        u32u a = *(const u32u *)s;
        u32u b = *(const u32u *)(s + n - 4);
        *(u32u *)d = a;
        *(u32u *)(d + n - 4) = b;
        return;
    }
    if (n <= 15) {
        u64u a = *(const u64u *)s;
        u64u b = *(const u64u *)(s + n - 8);
        *(u64u *)d = a;
        *(u64u *)(d + n - 8) = b;
        return;
    }
    v16u a = *(const v16u *)s;
    v16u b = *(const v16u *)(s + n - 16);
    *(v16u *)d = a;
    *(v16u *)(d + n - 16) = b;
}

void *MANTA_MEMCPY(void *restrict dst, const void *restrict src, size_t n) {
    unsigned char *restrict d = (unsigned char *restrict)dst;
    const unsigned char *restrict s = (const unsigned char *restrict)src;
    if (n <= 31) {
        copy_small(d, s, n);
        return dst;
    }
#ifdef __AVX2__
    if (n <= 64) {
        v32u a = *(const v32u *)s;
        v32u b = *(const v32u *)(s + n - 32);
        *(v32u *)d = a;
        *(v32u *)(d + n - 32) = b;
        return dst;
    }
    v32u tail1 = *(const v32u *)(s + n - 64);
    v32u tail2 = *(const v32u *)(s + n - 32);
    size_t i = 0;
    size_t limit = n - 64;
    while (i < limit) {
        v32u a = *(const v32u *)(s + i);
        v32u b = *(const v32u *)(s + i + 32);
        *(v32u *)(d + i) = a;
        *(v32u *)(d + i + 32) = b;
        i += 64;
    }
    *(v32u *)(d + n - 64) = tail1;
    *(v32u *)(d + n - 32) = tail2;
#else
    v16u tail1 = *(const v16u *)(s + n - 32);
    v16u tail2 = *(const v16u *)(s + n - 16);
    size_t i = 0;
    size_t limit = n - 32;
    while (i < limit) {
        v16u a = *(const v16u *)(s + i);
        v16u b = *(const v16u *)(s + i + 16);
        *(v16u *)(d + i) = a;
        *(v16u *)(d + i + 16) = b;
        i += 32;
    }
    *(v16u *)(d + n - 32) = tail1;
    *(v16u *)(d + n - 16) = tail2;
#endif
    return dst;
}

void *MANTA_MEMSET(void *dst, int c, size_t n) {
    unsigned char *d = (unsigned char *)dst;
    unsigned char b = (unsigned char)c;
    if (n <= 3) {
        if (n == 0) return dst;
        d[0] = b;
        d[n >> 1] = b;
        d[n - 1] = b;
        return dst;
    }
    uint64_t v64 = (uint64_t)b * 0x0101010101010101ULL;
    if (n <= 7) {
        u32u v32 = (u32u)v64;
        *(u32u *)d = v32;
        *(u32u *)(d + n - 4) = v32;
        return dst;
    }
    if (n <= 15) {
        *(u64u *)d = v64;
        *(u64u *)(d + n - 8) = v64;
        return dst;
    }
    v16u v16 = (v16u){b, b, b, b, b, b, b, b, b, b, b, b, b, b, b, b};
    if (n <= 31) {
        *(v16u *)d = v16;
        *(v16u *)(d + n - 16) = v16;
        return dst;
    }
#ifdef __AVX2__
    v32u v32 = (v32u){
        b, b, b, b, b, b, b, b, b, b, b, b, b, b, b, b,
        b, b, b, b, b, b, b, b, b, b, b, b, b, b, b, b,
    };
    if (n <= 64) {
        *(v32u *)d = v32;
        *(v32u *)(d + n - 32) = v32;
        return dst;
    }
    size_t i = 0;
    size_t limit = n - 64;
    while (i < limit) {
        *(v32u *)(d + i) = v32;
        *(v32u *)(d + i + 32) = v32;
        i += 64;
    }
    *(v32u *)(d + n - 64) = v32;
    *(v32u *)(d + n - 32) = v32;
#else
    size_t i = 0;
    size_t limit = n - 32;
    while (i < limit) {
        *(v16u *)(d + i) = v16;
        *(v16u *)(d + i + 16) = v16;
        i += 32;
    }
    *(v16u *)(d + n - 32) = v16;
    *(v16u *)(d + n - 16) = v16;
#endif
    return dst;
}

void *MANTA_MEMMOVE(void *dst, const void *src, size_t n) {
    unsigned char *d = (unsigned char *)dst;
    const unsigned char *s = (const unsigned char *)src;
    if (d == s || n == 0) {
        return dst;
    }
    if (n <= 31) {
        copy_small(d, s, n);
        return dst;
    }
    if ((uintptr_t)d < (uintptr_t)s || (uintptr_t)d >= (uintptr_t)s + n) {
        return MANTA_MEMCPY(dst, src, n);
    }
#ifdef __AVX2__
    if (n <= 64) {
        v32u a = *(const v32u *)s;
        v32u b = *(const v32u *)(s + n - 32);
        *(v32u *)d = a;
        *(v32u *)(d + n - 32) = b;
        return dst;
    }
    v32u head1 = *(const v32u *)s;
    v32u head2 = *(const v32u *)(s + 32);
    size_t i = n;
    while (i > 64) {
        i -= 64;
        v32u b = *(const v32u *)(s + i + 32);
        v32u a = *(const v32u *)(s + i);
        *(v32u *)(d + i + 32) = b;
        *(v32u *)(d + i) = a;
    }
    *(v32u *)(d + 32) = head2;
    *(v32u *)d = head1;
#else
    v16u head1 = *(const v16u *)s;
    v16u head2 = *(const v16u *)(s + 16);
    size_t i = n;
    while (i > 32) {
        i -= 32;
        v16u b = *(const v16u *)(s + i + 16);
        v16u a = *(const v16u *)(s + i);
        *(v16u *)(d + i + 16) = b;
        *(v16u *)(d + i) = a;
    }
    *(v16u *)(d + 16) = head2;
    *(v16u *)d = head1;
#endif
    return dst;
}
