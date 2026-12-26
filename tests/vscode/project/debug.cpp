// test.js stops at the line with "breakpoint" and types something for getline.
#include <fstream>
#include <iostream>
#include <map>
#include <string>
#include <vector>
#include <windows.h>

static bool is_console(DWORD which)
{
    DWORD mode;
    return GetConsoleMode(GetStdHandle(which), &mode) != 0;
}

int main()
{
    std::string text = "hello";
    std::vector<int> numbers = {10, 20, 30};
    std::map<std::string, int> ages = {{"Ada", 36}};
    std::cout << text << numbers.size() << ages.size() << std::endl; // breakpoint

    std::ofstream("started.txt") << "yes";
    std::string line;
    std::getline(std::cin, line);
    std::ofstream("result.txt") << "input " << is_console(STD_INPUT_HANDLE) << ", output "
                                << is_console(STD_OUTPUT_HANDLE) << ", typed " << line << std::endl;
    return 0;
}
