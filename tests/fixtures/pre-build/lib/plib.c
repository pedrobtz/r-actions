/* C half of the pre-build fixture's library. An input starting "BUG" reads
 * one byte past a heap buffer, which ASan sees only if pre-build compiled
 * this file with the sanitizer flags it was given. */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

int plib_check(const uint8_t *data, size_t size) {
    if (size < 3 || memcmp(data, "BUG", 3) != 0)
        return 0;
    char *copy = malloc(size);
    memcpy(copy, data, size);
    int last = copy[size];   /* one past the end */
    free(copy);
    return last;
}

int plib_unused(int x) {
    return x * 3;
}
