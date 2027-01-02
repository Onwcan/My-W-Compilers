// A program in C++ with a DLL in C++: both share objects, exceptions and types. That is what
// --mywc-dynamic is for. test-programs.ps1 also builds it without: then only the last check fails.
#include "check.h"
#include "parts.hpp"
#include <cstring>
#include <iostream>
#include <sstream>
#include <thread>

struct triangle : shape { int corners() const override { return 3; } };

int main() {
    std::cout << std::unitbuf;
    std::setvbuf(stdout, nullptr, _IONBF, 0);
    auto list = words("one two and a word with more than sixteen letters: incomprehensibilities");
    list.push_back(list.back() + " and more");
    check("strings and vectors", list.size() == 12 && list[1] == "two" && list.back() == "incomprehensibilities and more");

    std::unique_ptr<shape> s = make_square();
    triangle t;
    check("objects of the DLL", s->corners() == 4);
    check("dynamic_cast here", dynamic_cast<square *>(s.get()) && !dynamic_cast<triangle *>(s.get()));
    check("dynamic_cast there", is_square(*s) && !is_square(t));
    check("typeid", typeid(*s) == typeid(square) && type_name(t) == typeid(triangle).name());
    s.reset();

    bool caught = false;
    try { fail(7); } catch (const parts_error &e) { caught = e.number == 7 && !std::strncmp(e.what(), "from the DLL", 12); }
    check("an exception from the DLL", caught);
    caught = false;
    try { fail(8); } catch (const std::runtime_error &e) { caught = dynamic_cast<const parts_error *>(&e) != nullptr; }
    check("caught as its base class", caught);
    check("an exception from here ends in the DLL", caught_in_dll([] { throw parts_error("from here", 9); }) == "from here 9");
    std::exception_ptr kept;
    try { fail(10); } catch (...) { kept = std::current_exception(); }
    check("a kept exception", caught_in_dll([&] { std::rethrow_exception(kept); }).ends_with(" 10"));
    auto later = fail_later(11);
    caught = false;
    try { later.get(); } catch (const parts_error &e) { caught = e.number == 11; }
    check("an exception from a thread of the DLL", caught);

    std::ostringstream out;
    write_to(out);
    check("streams", out.str() == "from the DLL: 1.5\n");
    FILE *file = std::fopen("both.txt", "w+");
    char text[20] = "";
    if (file) {
        parts_write(file, "one");
        std::rewind(file);
        if (!std::fgets(text, sizeof text, file)) text[0] = 0;
        std::fclose(file);
    }
    check("one open file", !std::strcmp(text, "one 2.5\n"));

    // Both change it at the same time. That works only if both use the same locks.
    static shared_pair shared;
    std::thread there([] { parts_add(&shared, 200000); });
    for (int i = 0; i < 200000; i++) {
        pair_of_numbers old = shared.load();
        while (!shared.compare_exchange_weak(old, {old.first + 1, old.second + 2})) {}
    }
    there.join();
    pair_of_numbers sum = shared.load();
    check("one atomic variable of 16 bytes", sum.first == 400000 && sum.second == 800000);
    if (sum.first != 400000) std::cout << "counted " << sum.first << " of 400000\n";
    return failed;
}
