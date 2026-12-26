/* SPDX-License-Identifier: 0BSD
   Linked into every exe that mywc builds (not into DLLs, and not with --mywc-no-utf8).
   Runs before main():
   - Switches the console to UTF-8, and back to its old code page at exit. The manifest
     can't do this, because the console has a code page of its own. Without a console, as
     in GUI programs, this does nothing.
   - Keeps some stack in reserve for the moment when the main thread runs out of it.
     Windows needs stack to report that. If there is too little, the program ends with an
     access violation instead of a stack overflow, which hides the real cause. How much it
     needs depends on the PC; the 10 KB or so that are free by default aren't always
     enough. */
#include <stdlib.h>
#include <windows.h>

static UINT old_output, old_input;

static void mywc_utf8_restore(void)
{
    SetConsoleOutputCP(old_output);
    SetConsoleCP(old_input);
}

__attribute__((constructor)) static void mywc_stack_reserve(void)
{
    ULONG size = 32 * 1024;
    SetThreadStackGuarantee(&size);
}

__attribute__((constructor)) static void mywc_utf8_start(void)
{
    old_output = GetConsoleOutputCP();
    old_input = GetConsoleCP();
    if (old_output == 0 || (old_output == CP_UTF8 && old_input == CP_UTF8))
        return;
    SetConsoleOutputCP(CP_UTF8);
    SetConsoleCP(CP_UTF8);
    atexit(mywc_utf8_restore);
}
