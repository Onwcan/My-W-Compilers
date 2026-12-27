// C11, the library. Also built as C17. What mingw-w64 doesn't have yet is in test-compat.ps1
// ($gaps).
#include "check.h"
#include <assert.h>
#include <complex.h>
#include <errno.h>
#include <fenv.h>
#include <float.h>
#include <inttypes.h>
#include <math.h>
#include <stdalign.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <tgmath.h>
#include <time.h>
#include <uchar.h>
#include <wctype.h>

static_assert(alignof(double) == 8, "alignof");

static bool prints(const char *expected, const char *format, ...) {
    char text[200];
    va_list values;
    va_start(values, format);
    int length = vsnprintf(text, sizeof text, format, values);
    va_end(values);
    if (strcmp(text, expected) == 0 && length == (int)strlen(expected)) return true;
    printf("  expected %s, got %s\n", expected, text);
    return false;
}

static int compare(const void *a, const void *b) { return *(const int *)a - *(const int *)b; }

int main(void) {
    CHECK_STANDARD();
    atomic_int number = 1;
    atomic_flag flag = ATOMIC_FLAG_INIT;
    int expected = 4;
    atomic_fetch_add(&number, 3);
    check("stdatomic.h", atomic_compare_exchange_strong(&number, &expected, 9) && atomic_load(&number) == 9 &&
        !atomic_flag_test_and_set(&flag) && atomic_is_lock_free(&number));

    check("printf: %zu %lld %hhd %td", prints("5 -9223372036854775807 -1 7", "%zu %lld %hhd %td", (size_t)5, -INT64_MAX, 255, (ptrdiff_t)7));
    check("printf: long double", prints("1.250000 1.25", "%Lf %Lg", 1.25L, 1.25L));
    check("printf: %a and %e", prints("0x1.8p+0 1.500000e+00", "%a %e", 1.5, 1.5));
    check("printf: PRId64 and PRIuMAX", prints("-3 4", "%" PRId64 " %" PRIuMAX, (int64_t)-3, (uintmax_t)4));
    check("printf: inf and nan", prints("inf -inf nan", "%f %f %f", INFINITY, -INFINITY, fabs(NAN)));
    char small[4];
    const char *volatile longer = "longer";
    check("snprintf returns the full length", snprintf(small, sizeof small, "%s", longer) == 6 && strcmp(small, "lon") == 0);

    long long big = 0;
    size_t size = 0;
    long double precise = 0;
    char word[8] = "";
    check("sscanf: %lld %zu %Lf %7[a-z]", sscanf("-5000000000 7 2.5 abc", "%lld %zu %Lf %7[a-z]", &big, &size, &precise, word) == 4 &&
        big == -5000000000 && size == 7 && precise == 2.5L && strcmp(word, "abc") == 0);
    char *end;
    check("strtod, strtold and strtoll", strtod("0x1.8p1", &end) == 3.0 && *end == 0 && strtold("0.1", NULL) == 0.1L && strtoll("-0x10", NULL, 0) == -16);

    check("math.h: C99's functions", lround(2.5) == 3 && fma(2, 3, 4) == 10 && cbrt(27) == 3 && hypot(3, 4) == 5 && isnan(nan("")) &&
        remainder(5, 3) == -1 && log2(8) == 3 && fmax(1, NAN) == 1 && nextafter(1, 2) > 1);
    check("math.h: long double", fabsl(sqrtl(2.0L) * sqrtl(2.0L) - 2.0L) < 4 * LDBL_EPSILON && LDBL_MANT_DIG == 64);
    float single = 4;
    check("tgmath.h", sizeof sqrt(single) == sizeof(float) && sizeof sqrt(4) == sizeof(double) && sqrt(single) == 2);
    double complex z = 3 + 4 * I;
    check("complex.h", cabs(z) == 5 && creal(z * conj(z)) == 25 && cimag(csqrt(-4)) == 2);
    // volatile keeps the divisions between the calls: GCC may move them otherwise.
    volatile double one = 1, three = 3, down, up;
    fesetround(FE_DOWNWARD);
    down = one / three;
    fesetround(FE_UPWARD);
    up = one / three;
    fesetround(FE_TONEAREST);
    check("fenv.h: rounding", down < up);
    feclearexcept(FE_ALL_EXCEPT);
    volatile double zero = 0, infinite = one / zero;
    check("fenv.h: exceptions", fetestexcept(FE_DIVBYZERO) && isinf(infinite));

    char16_t utf16 = 0;
    mbstate_t state = { 0 };
    check("uchar.h", mbrtoc16(&utf16, "A", 1, &state) == 1 && utf16 == u'A' && sizeof(char32_t) == 4);
    check("wctype.h", iswalpha(L'A') && towupper(L'a') == L'A' && !iswdigit(L'x'));

    FILE *file = fopen("compat file.txt", "wb");
    if (file) fclose(file);
    errno = 0;
    FILE *again = fopen("compat file.txt", "wx");
    check("fopen: x refuses a file that exists", file && !again && errno == EEXIST);
    if (again) fclose(again);
    remove("compat file.txt");
    file = tmpfile();
    check("tmpfile", file && fputs("text", file) >= 0 && fseek(file, 0, SEEK_SET) == 0 && fgetc(file) == 't');
    if (file) fclose(file);

    struct timespec now = { 0 };
    check("timespec_get", timespec_get(&now, TIME_UTC) == TIME_UTC && now.tv_sec > 1700000000);
    struct tm day = { .tm_year = 124, .tm_mon = 1, .tm_mday = 30, .tm_hour = 12, .tm_isdst = -1 };
    char text[40] = "";
    mktime(&day);
    check("mktime and strftime", strftime(text, sizeof text, "%F %j %G-W%V", &day) && strcmp(text, "2024-03-01 061 2024-W09") == 0);
    void (*quick)(int) = quick_exit;
    check("quick_exit", quick != NULL);
    int items[] = { 3, 1, 2 }, key = 2;
    qsort(items, 3, sizeof *items, compare);
    check("qsort and bsearch", items[0] == 1 && bsearch(&key, items, 3, sizeof *items, compare) == &items[1]);
    return failed;
}
