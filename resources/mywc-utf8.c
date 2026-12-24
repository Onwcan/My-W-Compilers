/* SPDX-License-Identifier: 0BSD
   Linked into every exe that mywc builds (not into DLLs): switches the console to
   UTF-8 before main() and back to its old code page at exit. The manifest can't do
   this, because the console has a code page of its own. Without a console, as in GUI
   programs, it does nothing. */
#include <stdlib.h>
#include <windows.h>

static UINT old_output, old_input;

static void mywc_utf8_restore(void)
{
    SetConsoleOutputCP(old_output);
    SetConsoleCP(old_input);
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
