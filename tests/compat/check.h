// For the tests of the C and C++ standards: every feature prints one line, which
// test-compat.ps1 reads. The program ends with 1 if a feature doesn't work.
#include <stdio.h>

static int failed;

static void check(const char *feature, int works) {
    printf("%s: %s\n", works ? "ok" : "FAILED", feature);
    failed |= !works;
}

// STANDARD is the number that the standard itself asks for: -std= alone proves nothing.
#ifdef __cplusplus
#define CHECK_STANDARD() check("number of the standard", __cplusplus == STANDARD)
#else
#define CHECK_STANDARD() check("number of the standard", __STDC_VERSION__ == STANDARD)
#endif
