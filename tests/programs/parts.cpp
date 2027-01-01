// parts.dll: C++ inside, with functions for C and for C++ programs.
#define BUILDS_PARTS
#include "parts.hpp"
#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <sstream>
#include <thread>

static std::atomic<int> texts, gone;
struct leaves_a_mark { ~leaves_a_mark() { gone++; } };

extern "C" {
void parts_layout(size_t *numbers) {
    const size_t own[] = LAYOUT;
    std::copy(std::begin(own), std::end(own), numbers);
}
record parts_record(record old) {
    old.letter++;
    old.number *= 2;
    old.second = -old.second;
    old.color = BLUE;
    std::strcpy(old.name, "dll");
    return old;
}
void parts_sort(int *numbers, size_t count, compare_function in_order) {
    std::sort(numbers, numbers + count, in_order);
}
char *parts_text(const char *name) {
    std::string text = "hello " + std::string(name);
    char *copy = new char[text.size() + 1];
    std::strcpy(copy, text.c_str());
    texts++;
    return copy;
}
void parts_free(char *text) {
    delete[] text;
    texts--;
}
int parts_texts_in_use() { return texts; }
int parts_guard(work_function work, void *data, char *message, size_t size) {
    try {
        work(data);
    } catch (const std::exception &e) {
        std::snprintf(message, size, "%s", e.what());
        return 1;
    }
    return 0;
}
void parts_throw(const char *message) { throw std::runtime_error(message); }
void parts_threads(int count, work_function work, void *data) {
    std::vector<std::thread> threads;
    for (int i = 0; i < count; i++)
        threads.emplace_back([=] {
            thread_local leaves_a_mark mark;
            (void)&mark;
            work(data);
        });
    for (auto &thread : threads) thread.join();
}
int parts_threads_gone() { return gone; }
int parts_write(FILE *file, const char *text) { return std::fprintf(file, "%s %.1Lf\n", text, 2.5L); }
void *parts_own_memory(size_t size) { return std::malloc(size); }
void parts_add(void *pair, int times) {
    auto &shared = *static_cast<shared_pair *>(pair);
    for (int i = 0; i < times; i++) {
        pair_of_numbers old = shared.load();
        while (!shared.compare_exchange_weak(old, {old.first + 1, old.second + 2})) {}
    }
}
}

shape::~shape() = default;
int square::corners() const { return 4; }
std::unique_ptr<shape> make_square() { return std::make_unique<square>(); }
bool is_square(const shape &s) { return dynamic_cast<const square *>(&s) != nullptr; }
std::string type_name(const shape &s) { return typeid(s).name(); }
void fail(int number) { throw parts_error("from the DLL, long enough for memory of its own", number); }
std::string caught_in_dll(const std::function<void()> &work) {
    try {
        work();
    } catch (const parts_error &e) {
        return e.what() + (" " + std::to_string(e.number));
    } catch (const std::exception &e) {
        return std::string("only as std::exception: ") + e.what();
    }
    return "nothing";
}
std::future<int> fail_later(int number) {
    return std::async(std::launch::async, [number]() -> int { fail(number); return 0; });
}
std::vector<std::string> words(const std::string &text) {
    std::istringstream in(text);
    std::vector<std::string> found;
    for (std::string word; in >> word;) found.push_back(word);
    return found;
}
void write_to(std::ostream &out) { out << "from the DLL: " << 1.5 << std::endl; }
