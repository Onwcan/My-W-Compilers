// C23, the language.
#include "check.h"
#include <stddef.h>
#include <stdint.h>
#include <string.h>

static_assert(sizeof(int) == 4);

enum small : unsigned char { FIRST = 1, LAST = 255 };

constexpr int size = 4;

struct point { int x, y; };

[[nodiscard]] static int add(int a, int b) { return a + b; }
[[maybe_unused]] static void unused([[maybe_unused]] int value) {}
[[noreturn]] static void leave() { __builtin_exit(1); }
static int without_name(int, int second) { return second; }

#define LIST(first, ...) { first __VA_OPT__(,) __VA_ARGS__ }

static const unsigned char embedded[] = {
#embed "check.h" limit(2)
};

#ifdef NOT_THERE
#error "wrong branch"
#elifndef NOT_THERE
#define ELIFNDEF 1
#endif

thread_local int per_thread = 2;

int main() {
    CHECK_STANDARD();
    check("true, false and bool are keywords", _Generic(true, bool: 1, default: 0) && !false);
    int *nothing = nullptr;
    check("nullptr", nothing == nullptr && sizeof(nullptr_t) == sizeof(void *));
    int items[size] = {};
    check("constexpr and {}", sizeof items / sizeof *items == 4 && items[3] == 0);
    auto text = "text";
    typeof(items[0]) number = 7;
    typeof_unqual(embedded[0]) byte = 1;
    byte++;
    check("auto and typeof", strlen(text) == 4 && number == 7 && byte == 2);
    check("0b1010 and 1'000'000", 0b1010 == 10 && 1'000'000 == 1000000);
    check("enums with a type", sizeof(enum small) == 1 && LAST == 255);
    unsigned _BitInt(100) wide = 1;
    wide <<= 90;
    signed _BitInt(5) narrow = 15wb;
    check("_BitInt", (uint64_t)(wide >> 60) == 1ull << 30 && narrow == 15);
    check("#embed", sizeof embedded == 2 && embedded[0] == '/' && embedded[1] == '/');
    int many[] = LIST(1, 2, 3), one[] = LIST(1);
    check("__VA_OPT__", sizeof many == 12 && sizeof one == 4);
    check("#elifdef and #elifndef", ELIFNDEF);
    check("parameters without a name", without_name(1, 2) == 2);
    alignas(32) char buffer[32];
    check("alignas and thread_local are keywords", (uintptr_t)buffer % 32 == 0 && per_thread == 2 && alignof(double) == 8);
    struct point a = { 1, 2 };
    // The same struct again is the same type now.
    struct point { int x, y; } b = a;
    check("the same struct twice", b.y == 2);
    check("attributes", add(1, 2) == 3);
    check("u8 characters", _Generic(u8'a', unsigned char: 1, default: 0));
    int *kept = (static int[]){ 1, 2 };
    check("static compound literals", kept[1] == 2);
    if (failed > 1) leave();
    if (size == 4) {
        goto end;
    end:
    }
    check("a label at the end of a block", 1);
    return failed;
}
