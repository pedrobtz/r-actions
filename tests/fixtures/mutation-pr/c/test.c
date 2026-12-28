/* Checks lib_classify() at 5 and 0, lib_check() at -1 and lib_alloc() once:
 * `x >= 1` -> `x > 1` and `n < 0` -> `n <= 0` survive (nothing tests 1 or
 * 0), every other mutant of a changed, non-arid line is killed. */
#include <stdlib.h>
int lib_classify(int x);
int lib_check(int n);
int *lib_alloc(int n);
void lib_log(int x);
static int errored = 0;
void error(const char *fmt, int v) { (void) fmt; (void) v; errored = 1; }
int main(void) {
    int ok = lib_classify(5) == 1 && lib_classify(0) == 0;
    ok = ok && lib_check(-1) == -1 && errored && lib_check(3) == 3;
    int *p = lib_alloc(4);
    ok = ok && p != NULL;
    free(p);
    lib_log(3);
    return ok ? 0 : 1;
}
