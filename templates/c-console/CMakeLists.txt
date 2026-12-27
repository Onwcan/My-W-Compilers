cmake_minimum_required(VERSION 3.25)
project(@TARGET@ LANGUAGES C)

set(CMAKE_C_STANDARD 23)
add_compile_options(-Wall -Wextra)

# The program. New source files go into this list.
add_executable(@TARGET@
  src/main.c
  src/greeting.c
)

# The tests: programs that end with 0 if everything is right.
enable_testing()
add_executable(@TARGET@_test
  tests/greeting_test.c
  src/greeting.c
)
target_include_directories(@TARGET@_test PRIVATE src)
add_test(NAME greeting COMMAND @TARGET@_test)
