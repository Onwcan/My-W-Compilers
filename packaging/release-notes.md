First preview, for early testers. GCC 16.2.0 and G++ for Windows 11 x64, with two small commands: `mywc` for C and `mywcpp` for C++.

```powershell
mywc main.c -o main        # builds main.exe
mywc run main.c            # builds and runs in one step
mywcpp run main.cpp        # the same for C++
```

> [!WARNING]
> **The files in this preview aren't signed yet.** Smart App Control in Windows 11 blocks unsigned programs, and nobody can predict which ones, so the preview works reliably only on PCs where it is already off. Please don't turn it off just to try this: it protects the whole PC, and a signed version is planned.

### Install

1. Download `My_W_Compilers-0.1.0-x64.zip` below and unpack it, for example to `C:\`. That gives you the folder `C:\My_W_Compilers`.
2. Add its `bin` folder to your PATH, for example `C:\My_W_Compilers\bin`. The `README.txt` in the zip explains how.
3. Open a new terminal and run `mywc doctor`.

Nothing else is needed: no WSL, MSYS2, Visual Studio or runtime DLLs.

### What's in it

- `mywc` and `mywcpp`: they work like `gcc` and `g++`, and add `run`, `doctor` and `cache`
- finished programs that need no extra DLLs, use UTF-8 and have a 256 MB stack
- GCC 16.2.0, binutils 2.47, mingw-w64 14.0.0 (UCRT), gdb 18.1 with Python, GNU make 4.4.1 (`mingw32-make`)

Not there yet: an installer, winget, signed files and automatic signing. They are planned for v1.0.

### Files

- `My_W_Compilers-0.1.0-x64.zip`: the compiler. This is the only file you need.
- `My_W_Compilers-0.1.0-source.zip`: the source code of everything in it.
- `SHA256SUMS.txt`: checksums of both.

Problems, questions and ideas: please [open an issue](https://github.com/Onwcan/My-W-Compilers/issues).
