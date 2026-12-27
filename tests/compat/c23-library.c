// C23, the library. What mingw-w64 doesn't have yet is in test-compat.ps1 ($gaps).
#include "check.h"
#include <limits.h>
#include <math.h>
#include <stdckdint.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

static int sign(int x) {
    switch (x > 0) {
        case 0: return -1;
        case 1: return 1;
    }
    unreachable();
}

int main() {
    CHECK_STANDARD();
    check("unreachable in stddef.h", sign(5) == 1 && sign(-5) == -1);
    char text[20];
    check("printf: %b", snprintf(text, sizeof text, "%b", 10u) == 4 && strcmp(text, "1010") == 0);
    int sum;
    check("stdckdint.h", ckd_add(&sum, INT_MAX, 1) && !ckd_mul(&sum, 6, 7) && sum == 42);
    check("widths in limits.h", INT_WIDTH == 32 && LLONG_WIDTH == 64 && BOOL_WIDTH == 1);
    char *copy = strdup("copy");
    check("strdup", copy && strcmp(copy, "copy") == 0);
    free(copy);
    char part[8] = "";
    check("memccpy", memccpy(part, "ab.cd", '.', sizeof part) == part + 3 && strncmp(part, "ab.", 3) == 0);
    double number = 0;
    check("memalignment", memalignment(&number) >= alignof(double));
    bool overflow = ckd_sub(&sum, INT_MIN, 1);
    check("ckd_sub", overflow && sum == INT_MAX);
    return failed;
}
