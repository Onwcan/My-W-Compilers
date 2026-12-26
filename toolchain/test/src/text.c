/* Text of every width, for gdb. The last one ends with the euro sign, which is UTF-8 in
   the program. gdb reads them from the file: the program doesn't have to run. */
#include <uchar.h>
#include <wchar.h>

const wchar_t *wide = L"wide text";
const char16_t *sixteen = u"16-bit text";
const char32_t *thirtytwo = U"32-bit text";
const char *price = "5 \u20ac";

void stop_here(void) {}

int main(void) {
    stop_here();
    return 0;
}
