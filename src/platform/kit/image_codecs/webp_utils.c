/* libwebp's utils/utils.c, the one source of it that asks for memory, with
 * malloc, calloc and free made the call's own (codec_memory.h). Where the
 * adapter named a place to go to, one without memory goes there (webp_encode.c). */
#include <setjmp.h>
#define CRANE_CODEC_MEMORY_BY_NAME
#include "codec_memory.h"

static void *or_leave(void *block) {
    void *jump = crane_codec_escape();
    if (!block && jump) longjmp(*(jmp_buf *)jump, 1);
    return block;
}
#define malloc(size) or_leave(crane_codec_malloc(size))
#define calloc(count, size) or_leave(crane_codec_calloc(count, size))
#define free(block) crane_codec_free(block)
#include "src/utils/utils.c"
