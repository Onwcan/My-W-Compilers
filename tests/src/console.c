// Writes to a file whether input, output and errors are a console, and how many arguments came.
#include <stdio.h>
#include <windows.h>

static int is_console(DWORD which)
{
    DWORD mode;
    return GetConsoleMode(GetStdHandle(which), &mode) != 0;
}

int main(int argc, char **argv)
{
    FILE *file = fopen("console.txt", "w");
    if (!file)
        return 1;
    fprintf(file, "input %d, output %d, errors %d, arguments %d, last %s", is_console(STD_INPUT_HANDLE),
            is_console(STD_OUTPUT_HANDLE), is_console(STD_ERROR_HANDLE), argc - 1, argv[argc - 1]);
    return fclose(file);
}
