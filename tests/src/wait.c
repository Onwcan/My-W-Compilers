/* Says that it is ready, then waits for its input to end. */
#include <stdio.h>

int main(void)
{
    puts("version 1");
    fflush(stdout);
    while (getchar() != EOF)
        ;
    return 0;
}
