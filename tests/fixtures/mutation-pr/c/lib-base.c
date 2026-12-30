/* mutation-pr self-test: the merge base. lib-head.c is the pull request. */
#include <stdio.h>
#include <stdlib.h>

int lib_classify(int x) {
    if (x > 100)
        return 2;
    if (x > 0)
        return 1;
    return 0;
}
