/* Shows the code pages that the program runs with. */
#include <stdio.h>
#include <windows.h>

int main(void)
{
    printf("program %u, console output %u, input %u\n", GetACP(), GetConsoleOutputCP(), GetConsoleCP());
    return 0;
}
