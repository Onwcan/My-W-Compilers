// GCC needs the headers before the modules.
#include <cstdio>
#include <string>
import greeting;

int main() { std::puts(greet("module").c_str()); }
