// C++20, the language. Modules are in test-compat.ps1.
#include "check.h"
#include <compare>
#include <concepts>
#include <coroutine>
#include <exception>
#include <string>
#include <vector>

template <typename T> concept has_size = requires(T t) { { t.size() } -> std::convertible_to<std::size_t>; };
auto length(const has_size auto &t) { return t.size(); }
int length(const auto &) { return -1; }

struct version {
    int major, minor;
    auto operator<=>(const version &) const = default;
};

consteval int twice(int n) { return 2 * n; }
constinit int ready = twice(21);

struct name {
    char text[4];
    consteval name(const char (&t)[4]) { for (int i = 0; i < 4; i++) text[i] = t[i]; }
};
template <name N> constexpr char first = N.text[0];

enum class color { red, green };

// Counts up, one number each time it is asked.
struct numbers {
    struct promise_type {
        int value = 0;
        numbers get_return_object() { return {std::coroutine_handle<promise_type>::from_promise(*this)}; }
        std::suspend_always initial_suspend() noexcept { return {}; }
        std::suspend_always final_suspend() noexcept { return {}; }
        std::suspend_always yield_value(int n) { value = n; return {}; }
        void return_void() {}
        void unhandled_exception() { std::terminate(); }
    };
    std::coroutine_handle<promise_type> handle;
    ~numbers() { handle.destroy(); }
    int next() { handle.resume(); return handle.promise().value; }
};
numbers count(int from) { while (true) co_yield from++; }

constexpr int sum() {
    std::vector<int> v{1, 2, 3};
    int total = 0;
    for (int n : v) total += n;
    return total;
}

int main() {
    CHECK_STANDARD();
    check("concepts", length(std::string("abc")) == 3 && length(5) == -1);
    check("<=>", version{1, 2} < version{1, 3} && version{2, 0} != version{1, 9} && (version{1, 1} <=> version{1, 1}) == 0);
    check("consteval and constinit", ready == 42);
    version v{.major = 3, .minor = 4};
    check("initializers with names", v.major == 3 && v.minor == 4);
    check("objects as template arguments", first<"abc"> == 'a');
    auto generator = count(5);
    generator.next();
    check("coroutines", generator.next() == 6);
    using enum color;
    check("using enum", green == color::green);
    int total = 0;
    for (int offset = 10; int n : {1, 2}) total += n + offset;
    check("for with an initializer", total == 23);
    auto count_types = []<typename... T>(T...) { return sizeof...(T); };
    check("lambdas with template parameters", count_types(1, 'a', 2.0) == 3);
    version round(5, 6);
    check("structs with ( )", round.minor == 6);
    static_assert(sum() == 6);
    check("vector in constexpr", sum() == 6);
    check("char8_t", sizeof(u8"\u20ac") == 4 && std::same_as<decltype(u8'a'), char8_t>);
    if (total == 23) [[likely]] check("[[likely]]", 1);
    return failed;
}
