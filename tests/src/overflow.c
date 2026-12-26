/* Runs out of stack on a PC where Windows needs an unusual amount of it to report that:
   the handler, which runs during the report, uses 16 KB more. */
#include <windows.h>

static LONG CALLBACK handler(EXCEPTION_POINTERS *info)
{
    volatile char block[16 * 1024];
    (void)info;
    for (int i = sizeof block - 1; i >= 0; i -= 1024)
        block[i] = 0;
    return EXCEPTION_CONTINUE_SEARCH;
}

static int endless(int n)
{
    volatile char block[1000];
    block[0] = (char)n;
    return n < 0 ? 0 : endless(n + 1) + block[0];
}

int main(void)
{
    AddVectoredExceptionHandler(1, handler);
    return endless(0);
}
