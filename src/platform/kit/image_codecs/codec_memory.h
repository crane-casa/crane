/* What malloc is in the C decoders that take no allocator of their caller's
 * (libwebp, dav1d, NanoSVG): included ahead of those of their sources that ask for
 * memory (webp_utils.c, svg.c, and the config.h of av1_build.zig), so that each
 * block comes from the allocator of the decode that asks (codec_memory.zig). */
#ifndef CRANE_CODEC_MEMORY_H
#define CRANE_CODEC_MEMORY_H
#include <stddef.h>
/* The library's own names for these are declared first, and stay what they are. */
#include <stdlib.h>
void *crane_codec_malloc(size_t size);
void *crane_codec_calloc(size_t count, size_t size);
void *crane_codec_realloc(void *block, size_t size);
void crane_codec_free(void *block);
/* Where a library is left that goes on without looking at whether it got its
 * memory: a jmp_buf of its adapter's, kept with the decode that runs. */
void crane_codec_escape_to(void *jump);
void *crane_codec_escape(void);
#ifndef CRANE_CODEC_MEMORY_BY_NAME
#define malloc(size) crane_codec_malloc(size)
#define calloc(count, size) crane_codec_calloc(count, size)
#define realloc(block, size) crane_codec_realloc(block, size)
#define free(block) crane_codec_free(block)
#endif
#endif
