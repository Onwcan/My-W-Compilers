#include "count.h"

int count_step = 1;
static int count;

int count_up(void) { return count += count_step; }

#ifdef BUILDS_COUNT
#include <windows.h>
BOOL WINAPI DllMain(HINSTANCE dll, DWORD reason, LPVOID unused) {
    (void)dll;
    (void)unused;
    if (reason == DLL_PROCESS_ATTACH) count = 100;
    return TRUE;
}
#endif
