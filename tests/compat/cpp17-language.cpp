// C++17, the language.
#include "check.h"
#include <cstdint>
#include <stddef.h>
#include <string>
#include <tuple>
#include <type_traits>
#include <vector>

namespace outer::inner {
inline int shared = 3;
}

struct point { int x, y; };

template <typename T> struct box {
    T value;
    explicit box(T v) : value(v) {}
};

template <typename... T> auto add(T... values) { return (0 + ... + values); }

template <typename T> std::string kind(T value) {
    if constexpr (std::is_pointer_v<T>) return kind(*value) + "*";
    else return "value";
}

template <auto N> constexpr auto constant = N;

struct not_movable {
    int n;
    explicit not_movable(int x) : n(x) {}
    not_movable(const not_movable &) = delete;
};
not_movable make() { return not_movable(8); }

struct counter {
    int n = 1;
    auto later() { return [*this]() mutable { return ++n; }; }
};

struct alignas(128) wide { char c; };

[[nodiscard]] int important() { return 1; }

int no_throw() noexcept { return 1; }

int main() {
    CHECK_STANDARD();
    auto [x, y] = point{1, 2};
    int total = 0;
    for (const auto &[name, number] : std::vector<std::tuple<std::string, int>>{{"a", 1}, {"b", 2}}) total += number + int(name.size());
    check("structured bindings", x == 1 && y == 2 && total == 5);
    check("if constexpr", kind(&x) == "value*");
    if (auto n = important(); n == 1) total = 0;
    check("if with an initializer", total == 0);
    check("fold expressions", add(1, 2, 3) == 6 && add() == 0);
    box b(2.5);
    check("template arguments from a constructor", std::is_same_v<decltype(b), box<double>> && b.value == 2.5);
    check("inline variables and nested namespaces", outer::inner::shared == 3);
    check("template <auto>", constant<'a'> == 'a' && constant<5> == 5);
    check("returning what can't be copied", make().n == 8);
    constexpr auto square = [](int n) { return n * n; };
    static_assert(square(4) == 16);
    counter c;
    auto later = c.later();
    check("lambdas: constexpr and *this", later() == 2 && c.n == 1);
    std::vector<wide> aligned(3);
    check("new with a larger alignment", reinterpret_cast<std::uintptr_t>(aligned.data()) % 128 == 0);
    ::nullptr_t nothing = nullptr;
    check("nullptr_t without std::", nothing == nullptr);
    check("noexcept is part of the type", !std::is_same_v<decltype(&no_throw), int (*)()>);
    check("0x1.8p1 and u8''", 0x1.8p1 == 3.0 && u8'a' == 97);
    return failed;
}
