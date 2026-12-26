/* Shows whether Windows treats this program as a part of a Store package, and writes the
   file that the first argument names, so that others can check where it ends up. */
#include <stdio.h>
#include <windows.h>
#include <appmodel.h>

int main(int argc, char **argv)
{
    WCHAR name[128]; /* the longest name has 127 letters */
    UINT32 len = 128;
    LONG status = GetCurrentPackageFullName(&len, name);
    if (status == ERROR_SUCCESS)
        printf("package: %ls\n", name);
    else
        printf("package: none (%ld)\n", status);
    if (argc > 1) {
        FILE *f = fopen(argv[1], "w");
        if (!f)
            return 1;
        fputs("written by the program", f);
        fclose(f);
    }
    return 0;
}
