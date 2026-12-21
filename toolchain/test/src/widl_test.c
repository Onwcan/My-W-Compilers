/* Compiles and uses the header that widl made from widl_test.idl. */
#include <stdio.h>
#include "widl_test.h"

int main(void)
{
    IMywcTestVtbl vtbl = {0};
    printf("widl: %s\n", sizeof vtbl.Add == sizeof(void *) ? "ok" : "unexpected");
    return 0;
}
