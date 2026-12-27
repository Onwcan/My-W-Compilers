#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct item { int key; char name[16]; };

static int compare(const void *a, const void *b) {
    return ((const struct item *)a)->key - ((const struct item *)b)->key;
}

int main(void) {
    struct item items[100];
    int total = 0;
    for (int i = 0; i < 100; i++) {
        items[i].key = (i * 37) % 100 + 1;
        snprintf(items[i].name, sizeof items[i].name, "item %d", i);
    }
    qsort(items, 100, sizeof *items, compare);
    for (int i = 0; i < 100; i++) total += items[i].key * (strlen(items[i].name) > 0);
    printf("small %d\n", total);
    return 0;
}
