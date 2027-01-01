// Loads the DLL while it runs, twice: after FreeLibrary, the DLL starts again at 100.
#include <stdio.h>
#include <windows.h>

int main(void) {
    for (int i = 0; i < 2; i++) {
        HMODULE dll = LoadLibraryW(L"count.dll");
        int (*up)(void) = dll ? (int (*)(void))(void *)GetProcAddress(dll, "count_up") : NULL;
        int *step = dll ? (int *)(void *)GetProcAddress(dll, "count_step") : NULL;
        if (!up || !step) return 1;
        *step = 7;
        printf("%d\n", up());
        FreeLibrary(dll);
    }
    return GetModuleHandleW(L"count.dll") != NULL;
}
