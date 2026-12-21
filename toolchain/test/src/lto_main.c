/* Link-time optimization across two files (with lto_add.c). */
#include <stdio.h>

int add(int a, int b);

int main(void) {
    printf("lto: %d\n", add(40, 2));
    return 0;
}
