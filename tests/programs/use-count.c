// The same program for the static library and for the DLL, which starts at 100.
#include "count.h"
#include <stdio.h>

int main(void) {
    int first = count_up();
    count_step = 5;
    printf("%d %d\n", first, count_up());
    return 0;
}
