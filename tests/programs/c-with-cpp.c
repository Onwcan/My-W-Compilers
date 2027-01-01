// A program in C with a DLL in C++. The program has its runtime inside, the DLL uses GCC's DLLs.
#include "check.h"
#include "parts.h"
#include <errno.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <windows.h>

// The numbers of Visual Studio, so that DLLs of both compilers fit.
_Static_assert(sizeof(struct record) == 72 && offsetof(struct record, number) == 8, "record");
_Static_assert(offsetof(struct record, whole) == 20 && offsetof(struct record, large) == 24, "long");
_Static_assert(offsetof(struct record, wide) == 32 && offsetof(struct record, color) == 48, "bits");
_Static_assert(offsetof(struct record, pointer) == 56 && offsetof(struct record, name) == 64, "end");
_Static_assert(sizeof(struct packed) == 11 && offsetof(struct packed, small) == 9, "packed");
_Static_assert(sizeof(WIN32_FIND_DATAW) == 592 && sizeof(MSG) == 48 && sizeof(STARTUPINFOW) == 104, "Windows");
_Static_assert(sizeof(CONTEXT) == 1232 && offsetof(OVERLAPPED, hEvent) == 24 && sizeof(INPUT) == 40, "Windows");

static int larger_first(int a, int b) { return a > b; }

static void add_one(void *number) { atomic_fetch_add((_Atomic int *)number, 1); }

// An exception starts in the DLL, passes this function of C, and ends in the DLL.
static void calls_back(void *steps) {
    ++*(int *)steps;
    parts_throw("through C");
    ++*(int *)steps;
}

typedef struct { unsigned long long first, second; } pair;
static _Atomic pair shared;
static void add_to_pair(void *unused) {
    (void)unused;
    for (int i = 0; i < 2000; i++) {
        pair old = atomic_load(&shared), next;
        do {
            next.first = old.first + 1;
            next.second = old.second + 2;
        } while (!atomic_compare_exchange_weak(&shared, &old, next));
    }
}

int main(void) {
    const size_t own[] = LAYOUT;
    size_t theirs[LAYOUT_LENGTH] = {0};
    parts_layout(theirs);
    check("the same layout of structures in C and C++", memcmp(own, theirs, sizeof own) == 0);
    struct record r = {.letter = 'a', .number = 1.25, .whole = -7, .large = 1LL << 40, .second = 3, .pointer = &r, .name = "c"};
    r = parts_record(r);
    check("structures by value", r.letter == 'b' && r.number == 2.5 && r.whole == -7 && r.large == 1LL << 40 &&
          r.second == -3 && r.color == BLUE && r.pointer == &r && !strcmp(r.name, "dll"));

    int numbers[] = {3, 1, 4, 1, 5, 9, 2, 6};
    parts_sort(numbers, 8, larger_first);
    check("the DLL calls a function of C", numbers[0] == 9 && numbers[1] == 6 && numbers[7] == 1);
    char message[40] = "";
    int steps = 0;
    check("an exception passes a function of C", parts_guard(calls_back, &steps, message, sizeof message) == 1 &&
          steps == 1 && !strcmp(message, "through C"));

    char *text = parts_text("from C");
    check("who takes memory frees it", !strcmp(text, "hello from C") && parts_texts_in_use() == 1);
    parts_free(text);
    check("nothing is left", parts_texts_in_use() == 0);
    // Not good style, but programs do it. Both use the C library of Windows.
    char *memory = parts_own_memory(100);
    memset(memory, 1, 100);
    memory = realloc(memory, 5000);
    check("malloc there, realloc and free here", memory && memory[99] == 1);
    free(memory);

    FILE *file = fopen("both.txt", "w+");
    int written = file && fprintf(file, "program\n") > 0 && parts_write(file, "DLL") == 8 && fprintf(file, "program\n") > 0;
    char all[60] = "";
    if (file) {
        rewind(file);
        all[fread(all, 1, sizeof all - 1, file)] = 0;
        fclose(file);
    }
    check("both write to one open file", written && !strcmp(all, "program\nDLL 2.5\nprogram\n"));

    _Atomic int count = 0;
    parts_threads(8, add_one, &count);
    check("threads of the DLL call a function of C", count == 8);
    check("their thread_local objects are gone", parts_threads_gone() == 8);
    parts_threads(4, add_to_pair, NULL);
    pair sum = atomic_load(&shared);
    check("an atomic variable of 16 bytes", sum.first == 8000 && sum.second == 16000);
    return failed;
}
