/* C: printf of long double (needs MinGW's ANSI stdio) and a large stack frame. */
#include <stdio.h>

static int depth(int n) {
    volatile char frame[4096];
    frame[0] = (char)n;
    return n == 0 ? frame[0] : depth(n - 1) + 1;
}

int main(void) {
    long double x = 1.5L;
    printf("long double: %Lf\n", x);
    printf("recursion: %d\n", depth(100));
    return 0;
}
