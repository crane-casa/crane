/* The library of counted_program.zig (counted_profile_test.zig): C code that
 * calls a function of the program by its name, as the JPEG library calls the
 * kernels that Crane has for it (src/platform/kit/image_codecs/jpeg_vectors.c).
 */
#include <stdint.h>

uint64_t counted_step(uint64_t for_nobody, const uint32_t *number, uint64_t times);

uint64_t counted_library(const uint32_t *numbers, uint32_t len) {
    uint64_t sum = 0;
    for (uint32_t i = 0; i < len; i++)
        sum += counted_step(sum, numbers + i, i % 3);
    return sum;
}

/* What the program calls when no run asks for it. */
uint8_t counted_library_unasked(uint32_t len) {
    return (uint8_t)(len % 7);
}

/* What the program never calls. */
uint8_t counted_library_uncalled(uint32_t len) {
    return (uint8_t)(len % 5);
}
