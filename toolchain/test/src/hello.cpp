// C++: iostream, std::thread, std::mutex, exceptions and std::filesystem.
#include <filesystem>
#include <iostream>
#include <mutex>
#include <stdexcept>
#include <thread>
#include <vector>

int main() {
    std::mutex m;
    int sum = 0;
    std::vector<std::thread> threads;
    for (int i = 1; i <= 4; ++i)
        threads.emplace_back([&, i] {
            std::lock_guard<std::mutex> lock(m);
            sum += i;
        });
    for (auto &t : threads) t.join();
    std::cout << "threads: " << sum << "\n";

    try {
        throw std::runtime_error("caught");
    } catch (const std::exception &e) {
        std::cout << "exception: " << e.what() << "\n";
    }

    std::cout << "filesystem: "
              << (std::filesystem::exists(std::filesystem::current_path()) ? "ok" : "fail")
              << "\n";
    return 0;
}
