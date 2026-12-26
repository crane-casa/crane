/* What malloc is in the C decoders that take no allocator of their caller's
 * (libwebp, dav1d): included ahead of those of their sources that ask for memory
 * (webp_utils.c, and the config.h of av1_build.zig), so that each block comes
 * from the allocator of the decode that asks (codec_memory.zig). */
#ifndef CRANE_CODEC_MEMORY_H
#define CRANE_CODEC_MEMORY_H
#include <stddef.h>
/* The library's own names for these are declared first, and stay what they are. */
#include <stdlib.h>
void *crane_codec_malloc(size_t size);
void *crane_codec_calloc(size_t count, size_t size);
void *crane_codec_realloc(void *block, size_t size);
void crane_codec_free(void *block);
#define malloc(size) crane_codec_malloc(size)
#define calloc(count, size) crane_codec_calloc(count, size)
#define realloc(block, size) crane_codec_realloc(block, size)
#define free(block) crane_codec_free(block)
#endif
