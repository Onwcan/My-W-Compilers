# @NAME@

A library. `include` is for the programs that use it, `src` is only for the library itself.

| Command | What it does |
|---|---|
| `mywc test` | builds everything and runs the tests |
| `mywc run` | builds and starts the example, a program that uses the library |
| `mywc build --config release` | builds the fast version: `out/mywc/release/lib@TARGET@.a` |

Another project uses the library with these two lines in its `CMakeLists.txt`:

```cmake
add_subdirectory(path/to/this/folder @TARGET@)
target_link_libraries(your_program PRIVATE @TARGET@)
```

`mywc` is part of [My_W_Compilers](https://github.com/Onwcan/My-W-Compilers). Other compilers can build the project
with CMake and Ninja: `cmake --preset debug`, then `cmake --build out/build/debug`.
