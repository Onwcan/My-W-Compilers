// What a C++ program needs while it runs, whatever its standard.
#include "check.h"
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <future>
#include <iostream>
#include <memory>
#include <mutex>
#include <numeric>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <typeinfo>
#include <vector>

struct shape {
    virtual ~shape() = default;
    virtual int corners() const = 0;
};
struct square : shape { int corners() const override { return 4; } };
struct triangle : shape { int corners() const override { return 3; } };

static std::atomic<int> destroyed, made;
struct counted { ~counted() { destroyed++; } };
struct singleton { singleton() { made++; std::this_thread::sleep_for(std::chrono::milliseconds(20)); } };
singleton &only() { static singleton s; return s; }

[[noreturn]] void fail(int depth) {
    counted c;
    if (depth) fail(depth - 1);
    throw std::runtime_error("from below");
}

int main() {
    std::string text;
    try { fail(9); } catch (const std::exception &e) { text = e.what(); }
    check("exceptions clean up on their way", text == "from below" && destroyed == 10);
    std::unique_ptr<shape> s = std::make_unique<square>();
    check("dynamic_cast and typeid", dynamic_cast<square *>(s.get()) && !dynamic_cast<triangle *>(s.get()) && typeid(*s) == typeid(square));

    auto broken = std::async(std::launch::async, []() -> int { throw std::out_of_range("in a thread"); });
    bool caught = false;
    try { broken.get(); } catch (const std::out_of_range &) { caught = true; }
    check("exceptions from another thread", caught);
    std::vector<std::thread> threads;
    for (int i = 0; i < 8; i++) threads.emplace_back([] { only(); thread_local counted c; (void)&c; });
    for (auto &t : threads) t.join();
    check("static objects are made once", made == 1);
    check("thread_local objects are destroyed", destroyed == 18);

    std::mutex mutex;
    std::condition_variable changed;
    int turn = 0;
    std::string order;
    auto play = [&](int me) {
        for (int i = 0; i < 100; i++) {
            std::unique_lock lock(mutex);
            changed.wait(lock, [&] { return turn == me; });
            order += char('0' + me);
            turn = 1 - me;
            changed.notify_all();
        }
    };
    std::thread first(play, 0), second(play, 1);
    first.join();
    second.join();
    check("condition_variable", order.size() == 200 && order.substr(0, 4) == "0101");
    // The processor does this only with a lock, which is in a library of its own.
    struct two { long long first, second; };
    std::atomic<two> both(two{1, 2});
    two old = both.exchange({3, 4}), now = both;
    check("atomic variables of 16 bytes", old.first == 1 && old.second == 2 && now.first == 3 && now.second == 4);
    // Windows can end a wait too early, by up to one tick of its clock (16 ms).
    auto start = std::chrono::steady_clock::now();
    std::this_thread::sleep_for(std::chrono::milliseconds(100));
    std::chrono::duration<double, std::milli> slept = std::chrono::steady_clock::now() - start;
    bool right = slept.count() >= 80 && slept.count() < 10000;
    check("sleep_for and steady_clock", right);
    if (!right) std::cout << "slept " << slept.count() << " ms" << std::endl;
    std::istringstream in("12 3.5 word");
    int whole; double part; std::string word;
    check("streams", in >> whole >> part >> word && whole == 12 && part == 3.5 && word == "word");
    std::vector<double> values(1000);
    std::iota(values.begin(), values.end(), 1);
    double sum = 0;
    for (double v : values) sum += 1 / v;
    // Exact numbers: they must not depend on the optimization.
    std::cout.precision(15);
    std::cout << "sum " << sum << std::endl;
    return failed;
}
