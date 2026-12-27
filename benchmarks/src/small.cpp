#include <algorithm>
#include <iostream>
#include <map>
#include <string>
#include <vector>

int main() {
    std::map<std::string, int> count;
    std::vector<int> numbers;
    for (int i = 0; i < 100; i++) {
        numbers.push_back((i * 37) % 100 + 1);
        count["item " + std::to_string(i % 10)]++;
    }
    std::sort(numbers.begin(), numbers.end());
    int total = 0;
    for (int n : numbers) total += n;
    std::cout << "small " << total << ' ' << count.size() << '\n';
}
