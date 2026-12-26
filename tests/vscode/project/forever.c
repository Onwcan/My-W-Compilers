#include <stdio.h>
#include <windows.h>

int main(void)
{
    fclose(fopen("started.txt", "w"));
    for (;;)
        Sleep(10);
}
