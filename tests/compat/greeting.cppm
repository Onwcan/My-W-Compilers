// A module of C++20.
module;
#include <string>
export module greeting;

export std::string greet(const std::string &name) { return "hello " + name; }
