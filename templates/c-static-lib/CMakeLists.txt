cmake_minimum_required(VERSION 3.25)
project(@TARGET@ LANGUAGES C)

# The library. New source files go into this list.
add_library(@TARGET@ STATIC
  src/greeting.c
)
target_include_directories(@TARGET@ PUBLIC include)
target_compile_features(@TARGET@ PUBLIC c_std_23)
target_compile_options(@TARGET@ PRIVATE -Wall -Wextra)

# Not for projects that use the library.
if(PROJECT_IS_TOP_LEVEL)
  add_executable(@TARGET@_example example/main.c)
  target_link_libraries(@TARGET@_example PRIVATE @TARGET@)

  # The tests: programs that end with 0 if everything is right.
  enable_testing()
  add_executable(@TARGET@_test tests/greeting_test.c)
  target_link_libraries(@TARGET@_test PRIVATE @TARGET@)
  add_test(NAME greeting COMMAND @TARGET@_test)
endif()
