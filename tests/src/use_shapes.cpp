#include <iostream>
#include <stdexcept>
#include <string>

__declspec(dllimport) std::string shape(int corners);

int main()
{
    std::cout << shape(4) << '\n';
    try {
        shape(2);
    } catch (const std::invalid_argument &e) {
        std::cout << "caught: " << e.what() << '\n';
    }
}
