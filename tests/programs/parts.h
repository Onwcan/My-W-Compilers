// What parts.dll, written in C++, offers to programs in C. C++ programs use parts.hpp too.
#pragma once
#include <stddef.h>
#include <stdio.h>
#include <wchar.h>

#ifdef BUILDS_PARTS
#define PARTS __declspec(dllexport)
#else
#define PARTS __declspec(dllimport)
#endif

// The compiler decides where each member goes. C and C++, and every other compiler for Windows,
// must come to the same answer. Only long double isn't the same everywhere: it has 8 bytes in
// Visual Studio, so it has no place at the border of a DLL.
enum color { RED, GREEN, BLUE };
struct record {
    char letter;
    double number;
    short small;
    long whole;
    long long large;
    wchar_t wide;
    unsigned low : 3, high : 29;
    char first : 4;
    int second : 4;
    enum color color;
    void *pointer;
    char name[5];
};
#pragma pack(push, 1)
struct packed {
    char letter;
    double number;
    short small;
};
#pragma pack(pop)

// The size of both, and where some of the members are.
#define LAYOUT { sizeof(struct record), offsetof(struct record, number), offsetof(struct record, whole), \
        offsetof(struct record, large), offsetof(struct record, wide), offsetof(struct record, color),   \
        offsetof(struct record, pointer), offsetof(struct record, name), sizeof(struct packed),          \
        offsetof(struct packed, number), offsetof(struct packed, small) }
enum { LAYOUT_LENGTH = 11 };

#ifdef __cplusplus
extern "C" {
#endif
typedef int (*compare_function)(int a, int b);
typedef void (*work_function)(void *data);

PARTS void parts_layout(size_t *numbers);
PARTS struct record parts_record(struct record old); // a structure by value, both ways
PARTS void parts_sort(int *numbers, size_t count, compare_function in_order);
PARTS char *parts_text(const char *name); // parts_free has to free it
PARTS void parts_free(char *text);
PARTS int parts_texts_in_use(void);
PARTS int parts_guard(work_function work, void *data, char *message, size_t size); // 1: an exception
PARTS void parts_throw(const char *message);
PARTS void parts_threads(int count, work_function work, void *data);
PARTS int parts_threads_gone(void); // thread_local objects that were destroyed
PARTS int parts_write(FILE *file, const char *text);
PARTS void *parts_own_memory(size_t size); // from malloc
PARTS void parts_add(void *pair, int times); // see parts.hpp
#ifdef __cplusplus
}
#endif
