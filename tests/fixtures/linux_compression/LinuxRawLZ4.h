// Linux test adapter for the raw blocks used by the macOS Save codecs.
#pragma once
#include <stddef.h>
#include <stdint.h>

// Stable liblz4.so.1 block API. No framing or alternate codec is involved.
extern int LZ4_compress_default(const char *src, char *dst, int srcSize, int dstCapacity);
extern int LZ4_decompress_safe(const char *src, char *dst, int compressedSize, int dstCapacity);

static const int COMPRESSION_LZ4_RAW = 0x101;

static inline size_t compression_encode_buffer(uint8_t *dst, size_t cap,
                                                const uint8_t *src, size_t size,
                                                void *scratch, int algorithm) {
    return (size_t)LZ4_compress_default((const char *)src, (char *)dst, (int)size, (int)cap);
}

static inline size_t compression_decode_buffer(uint8_t *dst, size_t cap,
                                                const uint8_t *src, size_t size,
                                                void *scratch, int algorithm) {
    int n = LZ4_decompress_safe((const char *)src, (char *)dst, (int)size, (int)cap);
    return n > 0 ? (size_t)n : 0;
}
