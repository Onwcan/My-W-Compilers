// C++17, the library.
#include "check.h"
#include <algorithm>
#include <any>
#include <charconv>
#include <cmath>
#include <complex>
#include <ctime>
#include <execution>
#include <filesystem>
#include <fstream>
#include <functional>
#include <map>
#include <memory_resource>
#include <numeric>
#include <optional>
#include <random>
#include <regex>
#include <shared_mutex>
#include <string>
#include <string_view>
#include <variant>
#include <vector>

namespace fs = std::filesystem;
using namespace std::literals;

template <class... T> struct overloaded : T... { using T::operator()...; };
template <class... T> overloaded(T...) -> overloaded<T...>;

int main() {
    CHECK_STANDARD();
    std::optional<int> nothing, five = 5;
    check("optional", !nothing && five.value_or(1) == 5 && nothing.value_or(1) == 1);
    std::variant<int, std::string> either = "text";
    auto size = std::visit(overloaded{[](int) { return 0; }, [](const std::string &s) { return int(s.size()); }}, either);
    check("variant and visit", size == 4 && either.index() == 1);
    std::any thing = 1.5;
    bool caught = false;
    try { std::any_cast<int>(thing); } catch (const std::bad_any_cast &) { caught = true; }
    check("any", caught && std::any_cast<double>(thing) == 1.5);
    check("string_view", "hello world"sv.substr(6) == "world" && "abc"sv.find('c') == 2);

    // A folder name with Greek and Chinese letters and an emoji.
    fs::path folder = fs::temp_directory_path() / u"compat \u03a9 \u6e2c \U0001F600";
    fs::remove_all(folder);
    fs::create_directories(folder / "one" / "two");
    { std::ofstream(folder / "one" / u"\u03a9.txt") << "12345"; }
    int files = 0;
    std::uintmax_t bytes = 0;
    for (const auto &entry : fs::recursive_directory_iterator(folder)) {
        files++;
        if (entry.is_regular_file()) bytes += entry.file_size();
    }
    std::string read;
    std::ifstream(folder / "one" / u"\u03a9.txt") >> read;
    check("filesystem, with any letters", files == 3 && bytes == 5 && read == "12345" && fs::remove_all(folder) == 4 && !fs::exists(folder));

    char text[40];
    auto to = std::to_chars(text, text + sizeof text, 0.1);
    double back = 0;
    auto from = std::from_chars(text, to.ptr, back);
    check("charconv", std::string_view(text, to.ptr - text) == "0.1" && back == 0.1 && from.ec == std::errc());
    std::vector<int> numbers(100000);
    std::iota(numbers.begin(), numbers.end(), 0);
    std::sort(std::execution::par, numbers.begin(), numbers.end(), std::greater<>());
    auto total = std::reduce(std::execution::par_unseq, numbers.begin(), numbers.end(), 0LL);
    check("algorithms with std::execution", numbers.front() == 99999 && total == 4999950000);
    char memory[2000];
    std::pmr::monotonic_buffer_resource pool(memory, sizeof memory, std::pmr::null_memory_resource());
    std::pmr::vector<std::pmr::string> strings({"a text that is too long for the string itself"}, &pool);
    check("memory_resource", reinterpret_cast<char *>(strings.data()) >= memory && reinterpret_cast<char *>(strings.data()) < memory + sizeof memory);
    std::map<int, std::string> map{{1, "one"}, {2, "two"}}, other;
    auto node = map.extract(1);
    node.key() = 3;
    other.insert(std::move(node));
    check("moving map entries", other.at(3) == "one" && map.size() == 1 && other.insert_or_assign(3, "x").second == false);
    check("gcd, lcm, clamp", std::gcd(12, 18) == 6 && std::lcm(4, 6) == 12 && std::clamp(9, 1, 5) == 5);
    check("special math functions", std::abs(std::riemann_zeta(2.0) - 1.6449340668482264) < 1e-12 && std::hypot(2.0, 3.0, 6.0) == 7);
    check("invoke, apply, not_fn", std::invoke(&std::string::size, "abc"s) == 3 && std::apply(std::plus<>(), std::pair(1, 2)) == 3 && std::not_fn([] { return false; })());
    std::timespec now{};
    check("timespec_get", std::timespec_get(&now, TIME_UTC) == TIME_UTC && now.tv_sec > 1700000000);
    check("complex", std::abs(std::abs(std::acos(std::complex(2.0, 0.0)).imag()) - 1.3169578969248167) < 1e-12 && std::norm(std::proj(std::complex(3.0, 4.0))) == 25);
    std::shared_mutex mutex;
    std::shared_lock first(mutex), second(mutex);
    check("shared_mutex", first.owns_lock() && second.owns_lock());
    std::smatch match;
    std::string line = "size=42";
    check("regex", std::regex_match(line, match, std::regex(R"((\w+)=(\d+))")) && match[2] == "42");
    std::mt19937 random(1);
    check("random", random() == 1791095845u && std::uniform_int_distribution(1, 6)(random) <= 6);
    return failed;
}
