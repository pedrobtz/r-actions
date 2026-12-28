/* mutation-pr self-test: the merge base. lib-head.c is the pull request. */
#include <stdio.h>
#include <stdlib.h>

void error(const char *fmt, int v);

int lib_classify(int x) {
    if (x > 100)
        return 2;
    if (x >= 1)
        return 1;
    return 0;
}

int lib_check(int n) {
    if (n < 0)
        error("negative: %d", n - 1);
    return n;
}

void lib_log(int x) {
    printf("x = %d\n", x + 1);
}

int *lib_alloc(int n) {
    int *p = calloc(n, sizeof *p);
    if (!p)
        abort();
    return p;
}
