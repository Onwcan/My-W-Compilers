// Starts at wmain, as many programs for Windows do. Needs gcc's option -municode.
#include "check.h"
#include <wchar.h>

int wmain(int count, wchar_t **words) {
    check("arguments as UTF-16", count == 3 && !wcscmp(words[1], L"two words") && !wcscmp(words[2], L"\x011F\x6D4B\xD83D\xDE00"));
    return failed;
}
