/* The harness for the pre-build self-test. Everything it calls is in the
 * static library build.sh makes, which the job links through link-flags:
 * `sources` is empty. */
#include <stddef.h>
#include <stdint.h>
int plib_check(const uint8_t *data, size_t size);
int plib_count(const uint8_t *data, size_t size);
int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    (void)plib_check(data, size);
    (void)plib_count(data, size);
    return 0;
}
