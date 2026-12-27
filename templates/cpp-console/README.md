# @NAME@

| Command | What it does |
|---|---|
| `mywc run` | builds and starts the program |
| `mywc run -- Ada` | the same, with an argument for the program |
| `mywc test` | builds everything and runs the tests |
| `mywc watch` | builds and starts it again after every change |
| `mywc build --config release` | builds the fast version: `out/mywc/release/@TARGET@.exe` |

The program starts in `src/main.cpp`. New source files go into the list in `CMakeLists.txt`.

`mywc` is part of [My_W_Compilers](https://github.com/Onwcan/My-W-Compilers). Other compilers can build the project
with CMake and Ninja: `cmake --preset debug`, then `cmake --build out/build/debug`.
