// A DLL that passes a string and an exception to the program.
#include <stdexcept>
#include <string>

__declspec(dllexport) std::string shape(int corners)
{
    if (corners < 3)
        throw std::invalid_argument("too few corners for a shape that has an area");
    return "a shape with " + std::to_string(corners) + " corners, and some more text";
}
