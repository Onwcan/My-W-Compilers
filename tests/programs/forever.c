// Says that it runs by making the file running.txt, and never ends by itself.
#include <stdio.h>
#include <windows.h>

int main(void) {
    FILE *file = fopen("running.txt", "w");
    if (!file || fclose(file)) return 1;
    for (;;) Sleep(50);
}
