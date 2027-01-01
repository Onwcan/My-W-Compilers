// What parts.dll offers to programs in C++ that use the same C++ library as a DLL.
#pragma once
#include "parts.h"
#include <atomic>
#include <functional>
#include <future>
#include <memory>
#include <ostream>
#include <stdexcept>
#include <string>
#include <vector>

struct PARTS shape {
    virtual ~shape();
    virtual int corners() const = 0;
};
struct PARTS square : shape {
    int corners() const override;
};

struct parts_error : std::runtime_error {
    int number;
    parts_error(const std::string &text, int number) : std::runtime_error(text), number(number) {}
};

// 16 bytes: the processor can't do everything with it in one step, so a library has locks for it.
struct pair_of_numbers {
    unsigned long long first, second;
};
using shared_pair = std::atomic<pair_of_numbers>;

PARTS std::unique_ptr<shape> make_square();
PARTS bool is_square(const shape &s);
PARTS std::string type_name(const shape &s);
PARTS void fail(int number);
PARTS std::string caught_in_dll(const std::function<void()> &work);
PARTS std::future<int> fail_later(int number);
PARTS std::vector<std::string> words(const std::string &text);
PARTS void write_to(std::ostream &out);
