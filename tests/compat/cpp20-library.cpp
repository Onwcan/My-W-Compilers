// C++20, the library.
#include "check.h"
#include <algorithm>
#include <atomic>
#include <barrier>
#include <bit>
#include <chrono>
#include <cmath>
#include <format>
#include <latch>
#include <memory>
#include <numbers>
#include <numeric>
#include <ranges>
#include <semaphore>
#include <source_location>
#include <span>
#include <sstream>
#include <stop_token>
#include <string>
#include <syncstream>
#include <thread>
#include <vector>

using namespace std::literals;

int main() {
    CHECK_STANDARD();
    check("format", std::format("{:>5}|{:08.3f}|{:#x}|{}", "ab", 3.14159, 255, true) == "   ab|0003.142|0xff|true");
    std::vector<int> items{5, 2, 4, 1, 3};
    std::ranges::sort(items, std::greater());
    int total = 0;
    for (int n : items | std::views::filter([](int x) { return x % 2; }) | std::views::transform([](int x) { return x * 10; }) | std::views::take(2)) total += n;
    check("ranges and views", items.front() == 5 && total == 80);
    std::span<int> middle = std::span(items).subspan(1, 3);
    check("span", middle.size() == 3 && middle[0] == 4);

    using namespace std::chrono;
    constexpr year_month_day leap = 2024y / February / last;
    check("chrono: calendar", leap.day() == 29d && weekday(sys_days(leap)) == Thursday && std::format("{:%F}", leap) == "2024-02-29");
    // Windows has no zone files. The library brings its own.
    auto zone = locate_zone("Europe/Istanbul");
    auto noon = zoned_time(zone, sys_days(2024y / July / 1) + 12h);
    check("chrono: time zones", noon.get_local_time().time_since_epoch() - noon.get_sys_time().time_since_epoch() == 3h);

    std::atomic<int> turns = 0;
    {
        std::jthread worker([&](std::stop_token stop) { while (!stop.stop_requested()) { turns++; std::this_thread::yield(); } });
        while (turns == 0) std::this_thread::yield();
    }
    check("jthread and stop_token", turns > 0);
    std::latch done(4);
    std::barrier step(4);
    std::counting_semaphore<2> slots(2);
    std::atomic<int> inside = 0, most = 0;
    std::vector<std::jthread> threads;
    for (int i = 0; i < 4; i++) threads.emplace_back([&] {
        step.arrive_and_wait();
        slots.acquire();
        int now = ++inside, before = most;
        while (before < now && !most.compare_exchange_weak(before, now)) {}
        inside--;
        slots.release();
        done.count_down();
    });
    done.wait();
    check("latch, barrier and semaphore", inside == 0 && most >= 1 && most <= 2);
    std::atomic<bool> go = false;
    std::jthread waker([&] { go = true; go.notify_all(); });
    go.wait(false);
    check("waiting for an atomic", go);

    check("bit", std::popcount(0xffu) == 8 && std::bit_ceil(5u) == 8 && std::bit_cast<unsigned>(1.0f) == 0x3f800000 && std::endian::native == std::endian::little);
    check("source_location", std::string(std::source_location::current().file_name()).ends_with("cpp20-library.cpp"));
    check("numbers, midpoint and lerp", std::numbers::pi > 3.14 && std::midpoint(2, 8) == 5 && std::lerp(0.0, 10.0, 0.5) == 5);
    std::erase_if(items, [](int x) { return x > 3; });
    check("starts_with and erase_if", "file.txt"s.starts_with("file") && items.size() == 3);
    std::ostringstream text;
    { std::osyncstream(text) << "whole " << "lines"; }
    check("syncstream", text.str() == "whole lines");
    auto array = std::make_shared<int[]>(3, 7);
    check("make_shared for arrays", array[2] == 7);
    return failed;
}
