GCC 16.2.0 and G++ for Windows 11 x64, with two small commands: `mywc` for C and `mywcpp` for C++. This is the first version that isn't a preview.

```powershell
mywc run main.c            # builds and runs one file in one step
mywc new hello             # makes a small project
cd hello
mywc run                   # builds what changed, then starts the program
mywc test                  # builds, then runs the tests
```

### Which file do I need?

**The version in the [Microsoft Store](https://apps.microsoft.com/detail/9NZC81PBCH2B), if you aren't sure.** Microsoft signs it, so it works with Smart App Control on. This gets it too:

```powershell
winget install --id 9NZC81PBCH2B --source msstore
```

The installer and the zip below have the same compiler, and they can put `gcc`, `g++`, `gdb` and `make` on your PATH for other build tools. [Both versions compared](https://github.com/Onwcan/My-W-Compilers#install)

> [!WARNING]
> **The installer and the zip aren't signed.** Smart App Control in Windows 11 blocks unsigned programs, and nobody can predict which ones, so these two work reliably only on PCs where it is already off. Please don't turn it off for them: it protects the whole PC.

Programs that you build have no signature in either version, so Smart App Control can still block some of them. `mywc` explains it when that happens.

### New in 1.0.0

- **In the Microsoft Store:** signed, and kept up to date by the Store.
- **Every tool through `mywc`:** `mywc make`, `mywc windres`, `mywc objdump` and so on. They find each other and GCC, also if `gcc` isn't on PATH. `mywc gcc` is GCC without our defaults.
- **Next to other compilers:** the installer and `mywc doctor` tell you if `gcc` or `make` starts another program on your PC. Makefiles that use `$(CC)` now get our compiler.
- **Files that are only in the cloud,** as in OneDrive: if Windows can't get one, `mywc` names the file and the reason. Before, GCC said "Invalid argument".
- **`mywc doctor` and `mywc tools`** say when another window is still downloading CMake and Ninja.

### Fixed since 0.3.0

- **gdb works inside DLLs.** Before, it knew nothing about a program's DLLs, so breakpoints in them didn't work.
- **Icons and version texts:** `mywc main.c app.rc -o main` works without `gcc` on PATH.
- **`-lNAME` finds a DLL's import library.** Before, you had to name the file.
- **Atomic variables of 16 bytes** link without an extra option.
- **`mywc gdb`** says so if a program was built without `-g`.
- **`mywc run` and `mywc watch` notice a new header** that the compiler would now find first, for example in an earlier `-I` folder. Before, `run` could start the old program.
- **`mywc main.cpp util.c` builds the `.c` file as C,** as `gcc` does. Before, it became C++. C++ code needs `extern "C"` in front of the declaration of a C function. `mywcpp` still builds all of them as C++.
- **Signing in projects:** `mywc build` signs again after you chose another certificate or asked for a time stamp, also when there is nothing to compile. If the time stamp server doesn't answer, the build ends with an error.

### Install

**From the Store:** use the link or the command above, then open a new terminal and run `mywc doctor`. If you had the installer's version, uninstall that one first.

**With the installer:**

1. Download `My_W_Compilers-1.0.0-x64-setup.exe` below and start it. It installs for your user only and needs no administrator.
2. Open a new terminal and run `mywc doctor`.

Windows SmartScreen warns about new programs that aren't signed, so it can ask before the installer starts. Compare the file with `SHA256SUMS.txt` first (`Get-FileHash` in PowerShell shows its checksum), then decide.

**With the zip:** unpack `My_W_Compilers-1.0.0-x64.zip`, for example to `C:\`. The `README.txt` in it shows the one command that puts `mywc` on your PATH.

**From 0.2.0 or newer:** run `mywc update`. If you used the zip, it shows you where the new one is.

Nothing else is needed: no WSL, MSYS2, Visual Studio or runtime DLLs. Only projects (`mywc new`, `build`, `test`) use CMake and Ninja. If you don't have them, the first project asks before it downloads the official versions from GitHub (54 MB).

### What's in it

- `mywc` and `mywcpp`: they work like `gcc` and `g++`, and add commands such as `run`, `new`, `watch`, `gdb`, `init vscode`, `doctor`, `update` and `sign`. `mywc help` lists them all.
- finished programs that need no extra DLLs, use UTF-8 and have a 256 MB stack
- one question a day to GitHub, not in the Store version: is there a new version? `mywc` tells you in one line and installs nothing by itself. `mywc update off` turns it off. [What it sends](https://github.com/Onwcan/My-W-Compilers/blob/main/PRIVACY.md)
- the toolchain: GCC 16.2.0, binutils 2.47, mingw-w64 14.0.0 (UCRT), gdb 18.1 with Python, GNU make 4.4.1

### Files

- `My_W_Compilers-1.0.0-x64-setup.exe`: the installer.
- `My_W_Compilers-1.0.0-x64.zip`: the same without an installer.
- `My_W_Compilers-1.0.0-source.zip`: the source code of everything in it.
- `SHA256SUMS.txt`: checksums of the three.

Problems, questions and ideas: please [open an issue](https://github.com/Onwcan/My-W-Compilers/issues).
