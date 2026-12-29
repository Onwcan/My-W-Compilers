The third preview, for early testers: projects with several files. GCC 16.2.0 and G++ for Windows 11 x64, with two small commands: `mywc` for C and `mywcpp` for C++.

```powershell
mywc run main.c            # builds and runs one file in one step
mywc new hello             # makes a small project
cd hello
mywc run                   # builds what changed, then starts the program
mywc test                  # builds, then runs the tests
```

> [!WARNING]
> **The files in this preview aren't signed yet.** Smart App Control in Windows 11 blocks unsigned programs, and nobody can predict which ones, so the preview works reliably only on PCs where it is already off. Please don't turn it off just to try this: it protects the whole PC, and a signed version is planned.

### New in 0.3.0

- **Projects:** `mywc new`, `build`, `test` and `run` work with CMake projects, also with ones that weren't made with `mywc`. There are templates for a console program and a static library, in C and C++. [How it works](https://github.com/Onwcan/My-W-Compilers#projects)
- **CMake and Ninja when you need them:** the first project asks before it downloads the official versions (54 MB), and checks them. `mywc tools install` does the same at any time, and the installer can do it too.
- **Watch mode:** `mywc watch main.c` builds and runs again after every change. It works in projects too.
- **VS Code:** `mywc init vscode` also sets up whole projects, for building, debugging and testing.
- **`std::println` and stack traces work** without extra options. Before, the linker stopped with "undefined reference".
- **`import std` works:** `mywcpp run -std=c++23 -fmodules --compile-std-module main.cpp`. Before, the source of the module was missing.

### Fixed since 0.2.1

- **`mywc doctor` notices missing programs**, for example when a virus scanner removed one, and says how to get them back. A failed build mentions it too.
- **After a full disk,** `mywc run` could start an old program instead of building the changed one.
- **When a folder is the problem, `mywc` says so:** a path that is too long for Windows, or a folder for temporary files that is missing or read-only. Before, GCC only said "No such file or directory", even about files that are there.
- **C23 and C++17:** `nullptr_t` and `unreachable()` from `<stddef.h>` and `std::timespec_get` from `<ctime>` were missing.
- **Link-time optimization** with `-flto=auto` works when a folder has a space or an apostrophe in its name, as in `C:\Users\John Smith`, and `make` is on PATH.

### Install

**From 0.2.0 or 0.2.1:** run `mywc update`. If you used the zip, it shows you where the new one is.

**New here:**

1. Download `My_W_Compilers-0.3.0-x64-setup.exe` below and start it. It installs for your user only and needs no administrator.
2. Open a new terminal and run `mywc doctor`.

Windows SmartScreen warns about new programs that aren't signed, so it can ask before the installer starts. Compare the file with `SHA256SUMS.txt` first (`Get-FileHash` in PowerShell shows its checksum), then decide.

Without the installer: unpack `My_W_Compilers-0.3.0-x64.zip`, for example to `C:\`. The `README.txt` in it shows the one command that puts `mywc` on your PATH.

If you have 0.1.0, delete its folder and take it off your PATH.

Nothing else is needed: no WSL, MSYS2, Visual Studio or runtime DLLs.

### What's in it

- `mywc` and `mywcpp`: they work like `gcc` and `g++`, and add commands such as `run`, `new`, `watch`, `gdb`, `init vscode`, `doctor`, `update` and `sign`. `mywc help` lists them all.
- finished programs that need no extra DLLs, use UTF-8 and have a 256 MB stack
- one question a day to GitHub: is there a new version? `mywc` tells you in one line and installs nothing by itself. `mywc update off` turns it off. [What it sends](https://github.com/Onwcan/My-W-Compilers/blob/main/PRIVACY.md)
- the toolchain: GCC 16.2.0, binutils 2.47, mingw-w64 14.0.0 (UCRT), gdb 18.1 with Python, GNU make 4.4.1

Not there yet: signed files and winget (planned for v1.0).

### Files

- `My_W_Compilers-0.3.0-x64-setup.exe`: the installer. This is the only file you need.
- `My_W_Compilers-0.3.0-x64.zip`: the same without an installer.
- `My_W_Compilers-0.3.0-source.zip`: the source code of everything in it.
- `SHA256SUMS.txt`: checksums of the three.

Problems, questions and ideas: please [open an issue](https://github.com/Onwcan/My-W-Compilers/issues).
