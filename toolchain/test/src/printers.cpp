// The tests stop in stop_here() and print main's variables, which gdb shows with GCC's
// pretty-printers for the C++ standard library.
#include <map>
#include <memory>
#include <string>
#include <vector>

void stop_here() {}

int main() {
    std::string word = "hello";
    std::vector<int> numbers{1, 2, 3};
    std::map<std::string, int> ages{{"one", 1}, {"two", 2}};
    std::unique_ptr<int> owned = std::make_unique<int>(42);
    stop_here();
    return static_cast<int>(word.size() + numbers.size() + ages.size()) - 10 + *owned - 42;
}
