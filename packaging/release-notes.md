Fixes for the second preview, for early testers. GCC 16.2.0 and G++ for Windows 11 x64, with two small commands: `mywc` for C and `mywcpp` for C++.

```powershell
mywc main.c -o main        # builds main.exe
mywc run main.c            # builds and runs in one step
mywcpp run main.cpp        # the same for C++
```

> [!WARNING]
> **The files in this preview aren't signed yet.** Smart App Control in Windows 11 blocks unsigned programs, and nobody can predict which ones, so the preview works reliably only on PCs where it is already off. Please don't turn it off just to try this: it protects the whole PC, and a signed version is planned.

### Fixed since 0.2.0

- **gdb shows wide text:** `wchar_t`, `char16_t` and `std::wstring` appear as readable text. Before, gdb printed codes like `\167\151` or an error, and warned "could not convert ... to UTF-32" at breakpoints.
- **gcc reads source files in old encodings:** options such as `-finput-charset=CP1252` work now.
- **Installer:** the page "Ready to Install" is short and fits. A long text was cut off there.

For both fixes in the toolchain, GCC and gdb now include GNU libiconv. Programs that you build don't need it.

### Install

**From 0.2.0:** run `mywc update`. If you used the zip, it shows you where the new one is.

**New here:**

1. Download `My_W_Compilers-0.2.1-x64-setup.exe` below and start it. It installs for your user only and needs no administrator.
2. Open a new terminal and run `mywc doctor`.

Windows SmartScreen warns about new programs that aren't signed, so it can ask before the installer starts. Compare the file with `SHA256SUMS.txt` first (`Get-FileHash` in PowerShell shows its checksum), then decide.

Without the installer: unpack `My_W_Compilers-0.2.1-x64.zip`, for example to `C:\`. The `README.txt` in it shows the one command that puts `mywc` on your PATH.

If you have 0.1.0, delete its folder and take it off your PATH. The installer, updates, VS Code and signing [came with 0.2.0](https://github.com/Onwcan/My-W-Compilers/releases/tag/v0.2.0).

Nothing else is needed: no WSL, MSYS2, Visual Studio or runtime DLLs.

### What's in it

- `mywc` and `mywcpp`: they work like `gcc` and `g++`, and add commands such as `run`, `gdb`, `init vscode`, `doctor`, `update` and `sign`. `mywc help` lists them all.
- finished programs that need no extra DLLs, use UTF-8 and have a 256 MB stack
- one question a day to GitHub: is there a new version? `mywc` tells you in one line and installs nothing by itself. `mywc update off` turns it off. [What it sends](https://github.com/Onwcan/My-W-Compilers/blob/main/PRIVACY.md)
- the toolchain: GCC 16.2.0, binutils 2.47, mingw-w64 14.0.0 (UCRT), gdb 18.1 with Python, GNU make 4.4.1

Not there yet: projects with several files (planned for v0.3), signed files and winget (planned for v1.0).

### Files

- `My_W_Compilers-0.2.1-x64-setup.exe`: the installer. This is the only file you need.
- `My_W_Compilers-0.2.1-x64.zip`: the same without an installer.
- `My_W_Compilers-0.2.1-source.zip`: the source code of everything in it.
- `SHA256SUMS.txt`: checksums of the three.

Problems, questions and ideas: please [open an issue](https://github.com/Onwcan/My-W-Compilers/issues).
