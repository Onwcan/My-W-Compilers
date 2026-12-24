/* Uses about 100 MB of stack: too much for the 1 to 2 MB that Windows programs
   normally get. */
#include <stdio.h>

static int deep(int n)
{
    volatile char block[1000];
    block[0] = (char)n;
    return n == 0 ? 0 : deep(n - 1) + 1 + 0 * block[0];
}

int main(void)
{
    printf("depth %d\n", deep(100000));
    return 0;
}
