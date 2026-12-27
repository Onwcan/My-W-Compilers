// C11, the language. Also built as C17, which only corrects C11.
#include "check.h"
#include <stddef.h>
#include <stdint.h>
#include <string.h>

_Static_assert(sizeof(void *) == 8, "64-bit");

#define KIND(x) _Generic((x), int: 1, double: 2, char *: 3, default: 4)

struct shape {
    int kind;
    union {
        struct { int width, height; };
        double radius;
    };
};

struct list { size_t count; int items[]; };

struct aligned { char c; _Alignas(64) char buffer[64]; };

static _Thread_local int per_thread = 5;

static _Noreturn void leave(void) { fflush(stdout); __builtin_exit(1); }

static int sum(const int *items, size_t count) {
    int total = 0;
    for (size_t i = 0; i < count; i++) total += items[i];
    return total;
}

int main(void) {
    CHECK_STANDARD();
    check("_Generic", KIND(1) == 1 && KIND(1.0) == 2 && KIND("a") == 3 && KIND(1L) == 4);
    struct shape s = { .kind = 1, .width = 3, .height = 4 };
    check("anonymous structs and unions", s.width * s.height == 12 && offsetof(struct shape, radius) == 8);
    check("_Alignas and _Alignof", offsetof(struct aligned, buffer) == 64 && _Alignof(struct aligned) == 64);
    char stack_buffer[3 + 1];
    _Alignas(64) char aligned_buffer[64];
    check("_Alignas on the stack", (uintptr_t)aligned_buffer % 64 == 0 && sizeof stack_buffer == 4);
    per_thread++;
    check("_Thread_local", per_thread == 6);
    _Atomic int counter = 1;
    counter += 2;
    check("_Atomic", counter == 3);
    check("text as UTF-8, UTF-16 and UTF-32", sizeof u8"\u20ac" == 4 && sizeof u"\u20ac" == 4 && sizeof U"\u20ac" == 8);
    check("compound literals", sum((int[]){ 1, 2, 3 }, 3) == 6);
    int by_index[10] = { [2] = 5, [9] = 1 };
    check("initializers with names and indexes", sum(by_index, 10) == 6 && by_index[2] == 5);
    size_t length = 4;
    int variable[length];
    memset(variable, 0, sizeof variable);
    check("arrays with a variable length", sizeof variable == 4 * sizeof(int) && sum(variable, length) == 0);
    check("arrays at the end of a struct", offsetof(struct list, items) == sizeof(struct list));
    if (per_thread != 6) leave();
    check("_Noreturn", 1);
    check("bool and long long", (_Bool)0.5 == 1 && sizeof(long long) == 8 && 1LL << 40 == 1099511627776);
    return failed;
}
