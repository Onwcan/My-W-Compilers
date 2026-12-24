// Reads past the end of a vector. Only --debug notices it.
#include <cstdio>
#include <vector>

int main()
{
    std::vector<int> v(3);
    v.reserve(10);
    volatile std::size_t i = 5;
    std::printf("read %d\n", v[i] * 0);
}
