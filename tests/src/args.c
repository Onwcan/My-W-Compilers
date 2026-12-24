/* Shows its arguments and its input, and returns 42. */
#include <stdio.h>

int main(int argc, char **argv)
{
    char line[100];
    for (int i = 1; i < argc; i++)
        printf("[%s]", argv[i]);
    if (fgets(line, sizeof line, stdin))
        printf(" input: %s", line);
    return 42;
}
