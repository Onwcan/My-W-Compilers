// C++23, the language.
#include "check.h"
#include <cstddef>
#include <stdfloat>
#include <string>
#include <type_traits>

struct text {
    std::string value;
    // One function for constant, changeable and temporary objects.
    template <typename Self> auto &&get(this Self &&self) { return std::forward<Self>(self).value; }
};

struct grid {
    int cells[2][3]{{1, 2, 3}, {4, 5, 6}};
    int &operator[](std::size_t row, std::size_t column) { return cells[row][column]; }
};

struct doubler { static int operator()(int n) { return 2 * n; } };

constexpr int where() {
    if consteval { return 1; } else { return 2; }
}

int half(int n) {
    [[assume(n >= 0)]];
    return n / 2;
}

#ifdef NOT_THERE
#error "wrong branch"
#elifndef NOT_THERE
#define ELIFNDEF 1
#endif

int main() {
    CHECK_STANDARD();
    text t{"abc"};
    const text fixed{"de"};
    check("deducing this", t.get().size() == 3 && std::is_same_v<decltype(fixed.get()), const std::string &>);
    grid g;
    g[1, 2] = 9;
    check("[ ] with several arguments", g[1, 2] == 9 && g[0, 1] == 2);
    check("static operator()", doubler::operator()(4) == 8);
    constexpr int early = where();
    volatile int late = where();
    check("if consteval", early == 1 && late == 2);
    auto copy = auto(t.value);
    copy += "d";
    check("auto(x)", t.value.size() == 3 && copy.size() == 4);
    check("5uz", std::is_same_v<decltype(5uz), std::size_t>);
    check("[[assume]]", half(10) == 5);
    check("#elifndef", ELIFNDEF);
    check("\\N{names of letters}", std::string("\N{LATIN SMALL LETTER A}") == "a" && "\x{41}"[0] == 'A');
    std::float32_t small = 1.5f32;
    std::float128_t large = 1.0f128 / 3;
    check("float32_t and float128_t", sizeof small == 4 && sizeof large == 16 && large * 3 == 1.0f128);
    auto recursive = [](this auto self, int n) -> int { return n < 2 ? n : self(n - 1) + self(n - 2); };
    check("lambdas that call themselves", recursive(10) == 55);
    return failed;
}
