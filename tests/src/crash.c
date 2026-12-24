/* Crashes in the way that its argument names. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv)
{
    volatile int zero = 0;
    int *volatile null = NULL;
    puts("before");
    fflush(stdout);
    if (argc > 1 && strcmp(argv[1], "null") == 0)
        *null = 1;
    if (argc > 1 && strcmp(argv[1], "divide") == 0)
        return 100 / zero; /* GCC turns 1 / x into a comparison, which cannot crash. */
    if (argc > 1 && strcmp(argv[1], "abort") == 0)
        abort();
    return 0;
}
