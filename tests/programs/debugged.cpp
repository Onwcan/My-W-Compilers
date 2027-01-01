// test-programs.ps1 looks into this program with gdb. It finds its breakpoints by the comments.
#include "parts.hpp"
#include <condition_variable>
#include <iostream>
#include <map>
#include <mutex>
#include <optional>
#include <thread>
#include <unordered_map>

struct point { int x, y; };

static std::mutex mutex;
static std::condition_variable changed;
static int waiting;
static bool over;

static void wait_here(int number) {
    std::unique_lock lock(mutex);
    waiting++;
    changed.notify_all();
    changed.wait(lock, [] { return over; });
    std::cout << "thread " << number << " ends" << std::endl;
}

static int add(int a, int b) {
    int sum = a + b;
    return sum; // in add
}

static int in_order(int a, int b) {
    return a < b; // called by the DLL
}

int main(int count, char **words) {
    std::string typed;
    std::getline(std::cin, typed);
    std::vector<int> numbers{3, 1, 2};
    std::map<std::string, int> ages{{"ada", 36}};
    std::unordered_map<int, std::string> names{{7, "seven"}};
    std::optional<double> half = 0.5;
    std::unique_ptr<point> place(new point{4, 5});
    int total = 0;
    for (int i = 1; i <= 5; i++)
        total = add(total, i);
    std::thread first(wait_here, 1), second(wait_here, 2);
    std::unique_lock lock(mutex);
    changed.wait(lock, [] { return waiting == 2; });
    over = true; // both threads wait
    lock.unlock();
    changed.notify_all();
    first.join();
    second.join();
    int *start = numbers.data();
    size_t length = numbers.size();
    parts_sort(start, length, in_order); // in the DLL
    std::cout << "typed " << typed << ", total " << total << ", last word " << words[count - 1] << ", "
              << ages.size() + names.size() + *half + place->x + numbers[0] << std::endl;
}
