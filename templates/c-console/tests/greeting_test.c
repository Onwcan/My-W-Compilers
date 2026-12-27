/* "mywc test" builds and runs this. It ends with 0 if everything is right. */
#include <stdio.h>
#include <string.h>

#include "greeting.h"

static int failures;

static void check(const char *name, const char *expected)
{
    char text[100];

    greeting(text, sizeof text, name);
    if (strcmp(text, expected) != 0) {
        printf("got \"%s\", expected \"%s\"\n", text, expected);
        failures++;
    }
}

int main(void)
{
    check("Ada", "Hello, Ada!");
    check("", "Hello, !");
    return failures != 0;
}
