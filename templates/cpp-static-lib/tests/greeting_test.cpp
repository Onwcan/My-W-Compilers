// "mywc test" builds and runs this. It ends with 0 if everything is right.
#include <iostream>

#include "greeting.hpp"

static int failures = 0;

static void check(std::string_view name, std::string_view expected)
{
    const std::string text = greeting(name);
    if (text != expected) {
        std::cout << "got \"" << text << "\", expected \"" << expected << "\"\n";
        ++failures;
    }
}

int main()
{
    check("Ada", "Hello, Ada!");
    check("", "Hello, !");
    return failures != 0;
}
