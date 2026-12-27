#include "greeting.hpp"

#include <format>

std::string greeting(std::string_view name)
{
    return std::format("Hello, {}!", name);
}
