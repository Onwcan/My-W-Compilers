#include <iostream>
#include <stdexcept>
#include <string>
#include <thread>

int main()
{
    std::string text;
    std::thread([&] { text = "thread"; }).join();
    try {
        throw std::runtime_error("exception");
    } catch (const std::exception &e) {
        std::cout << "hello from C++, " << text << ", " << e.what() << '\n';
    }
}
