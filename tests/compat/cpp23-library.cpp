// C++23, the library.
#include "check.h"
#include <algorithm>
#include <bit>
#include <expected>
#include <flat_map>
#include <functional>
#include <generator>
#include <mdspan>
#include <memory>
#include <optional>
#include <print>
#include <ranges>
#include <spanstream>
#include <stacktrace>
#include <string>
#include <utility>
#include <vector>

std::expected<int, std::string> parse(const std::string &text) {
    if (text.empty()) return std::unexpected("empty");
    return std::stoi(text);
}

std::generator<int> squares(int count) { for (int i = 1; i <= count; i++) co_yield i * i; }

enum class level : short { high = 3 };

[[gnu::noinline]] std::string where() { return std::to_string(std::stacktrace::current()); }

int main() {
    CHECK_STANDARD();
    std::print("ok: {}\n", "print");
    std::println("ok: {}{}", "print", "ln");
    check("expected", parse("5").transform([](int n) { return n + 1; }).value() == 6 && parse("").error() == "empty");
    int total = 0;
    for (int n : squares(3)) total += n;
    check("generator", total == 14);
    std::vector cells{1, 2, 3, 4, 5, 6};
    std::mdspan grid(cells.data(), 2, 3);
    check("mdspan", grid[1, 2] == 6 && grid.extent(0) == 2);
    std::flat_map<std::string, int> ages{{"b", 2}, {"a", 1}};
    check("flat_map", ages.begin()->first == "a" && ages.contains("b"));
    auto even = std::views::iota(1, 10) | std::views::filter([](int n) { return n % 2 == 0; }) | std::ranges::to<std::vector>();
    check("ranges::to", even == std::vector{2, 4, 6, 8});
    std::string joined;
    for (auto [index, value] : std::views::enumerate(even)) joined += std::to_string(index) + std::to_string(value);
    for (auto [a, b] : std::views::zip(even, cells)) joined += std::to_string(a * b);
    int groups = 0;
    for ([[maybe_unused]] auto group : cells | std::views::chunk(4)) groups++;
    check("views: enumerate, zip, chunk", joined == "02142638" "281832" && groups == 2);
    check("fold_left and contains", std::ranges::fold_left(cells, 0, std::plus()) == 21 && std::ranges::contains(cells, 4));
    std::move_only_function<int()> owner = [p = std::make_unique<int>(3)] { return *p; };
    check("move_only_function", owner() == 3);
    std::optional<int> four = 4;
    check("optional: and_then", four.and_then([](int n) { return std::optional(n * 2); }).or_else([] { return std::optional(0); }) == 8);
    check("byteswap and to_underlying", std::byteswap(0x01020304u) == 0x04030201 && std::to_underlying(level::high) == 3);
    check("string: contains", std::string("needle in hay").contains("in"));
    char buffer[16];
    std::ospanstream stream(buffer);
    stream << 42;
    check("spanstream", std::string(stream.span().begin(), stream.span().end()) == "42");
    std::string trace = where();
    check("stacktrace", !trace.empty());
    // Names need debug information, which these programs don't have at every level.
    return failed;
}
