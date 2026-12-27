// C++26, which isn't finished: what GCC has of it so far.
#include "check.h"
#include <inplace_vector>
#include <numeric>
#include <optional>
#include <string>

template <typename... T> auto last(T... values) { return values...[sizeof...(T) - 1]; }

int positive(int n) pre(n > 0) { return n; }

void old() = delete("use the new one");

constexpr int caught() {
    try { throw 5; } catch (int n) { return n; }
    return 0;
}

int main() {
    CHECK_STANDARD();
    check("pack indexing", last(1, 'a', 2.5) == 2.5);
    auto [_, kept] = std::pair(1, 2);
    auto [_, other] = std::pair(3, 4);
    check("_ as a placeholder", kept + other == 6);
    check("contracts", positive(3) == 3);
    static_assert(caught() == 5);
    check("exceptions in constexpr", caught() == 5);
    std::inplace_vector<int, 4> few{1, 2, 3};
    few.push_back(4);
    check("inplace_vector", few.size() == 4 && few.capacity() == 4);
    int seen = 0;
    for (int n : std::optional(7)) seen = n;
    check("optional in a for loop", seen == 7);
    check("saturating arithmetic", std::saturating_add<unsigned char>(200, 100) == 255);
    return failed;
}
