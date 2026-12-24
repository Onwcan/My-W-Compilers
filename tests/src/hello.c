#include <stdio.h>

int main(void)
{
    printf("hello from C, %.1Lf %zu\n", 1.5L, sizeof(void *));
    return 0;
}
