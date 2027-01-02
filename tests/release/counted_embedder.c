/* A C program with the library of counted_embedded.zig in it
 * (counted_profile_test.zig), as examples/c-consumer is one with libcrane.
 */
#include <inttypes.h>
#include <stdio.h>

uint64_t counted_sum(void);
uint64_t counted_unasked(size_t len);
uint32_t counted_asked(void);

int main(void) {
    counted_asked();
    printf("%" PRIu64 " %" PRIu64 " %" PRIu32 "\n", counted_sum(), counted_unasked(999), counted_asked());
    return 0;
}
