Second preview, for early testers. GCC 16.2.0 and G++ for Windows 11 x64, with two small commands: `mywc` for C and `mywcpp` for C++. New: an installer, updates, a setup for VS Code, and signing with your own certificate.

```powershell
mywc main.c -o main        # builds main.exe
mywc run main.c            # builds and runs in one step
mywcpp run main.cpp        # the same for C++
```

> [!WARNING]
> **The files in this preview aren't signed yet.** Smart App Control in Windows 11 blocks unsigned programs, and nobody can predict which ones, so the preview works reliably only on PCs where it is already off. Please don't turn it off just to try this: it protects the whole PC, and a signed version is planned.

### Install

1. Download `My_W_Compilers-0.2.0-x64-setup.exe` below and start it. It installs for your user only and needs no administrator.
2. Open a new terminal and run `mywc doctor`.

Windows SmartScreen warns about new programs that aren't signed, so it can ask before the installer starts. Compare the file with `SHA256SUMS.txt` first (`Get-FileHash` in PowerShell shows its checksum), then decide.

Without the installer: unpack `My_W_Compilers-0.2.0-x64.zip`, for example to `C:\`. The `README.txt` in it shows the one command that puts `mywc` on your PATH.

If you have 0.1.0, delete its folder and take it off your PATH. From this version on, `mywc update` installs new versions.

Nothing else is needed: no WSL, MSYS2, Visual Studio or runtime DLLs.

### New since 0.1.0

- **Installer:** puts `mywc` and `mywcpp` on PATH, and also `gcc`, `g++`, `gdb` and `make` if you want. You can uninstall it in Windows' settings.
- **`mywc update`:** installs the newest version. Once a day, `mywc` also asks GitHub whether there is one, and tells you in one line. `mywc update off` turns that off. [What it sends](https://github.com/Onwcan/My-W-Compilers/blob/main/PRIVACY.md)
- **`mywc init vscode`:** sets up a project folder for VS Code: build, run and debug.
- **`mywc gdb main.exe`:** finds bugs with gdb.
- **`mywc sign`:** if you already have a certificate for signing programs, `mywc` can sign everything you build with it.
- **`mywc notices`:** writes the license notices to put next to a program that you share.
- **Clearer explanations:** `run` and `doctor` say more about Smart App Control, Windows Firewall and Dev Drive.

### What's in it

- `mywc` and `mywcpp`: they work like `gcc` and `g++`, and add the commands above, `run`, `doctor` and `cache`
- finished programs that need no extra DLLs, use UTF-8 and have a 256 MB stack
- the same toolchain as in 0.1.0: GCC 16.2.0, binutils 2.47, mingw-w64 14.0.0 (UCRT), gdb 18.1 with Python, GNU make 4.4.1

Not there yet: signed files and winget. They are planned for v1.0.

### Files

- `My_W_Compilers-0.2.0-x64-setup.exe`: the installer. This is the only file you need.
- `My_W_Compilers-0.2.0-x64.zip`: the same without an installer.
- `My_W_Compilers-0.2.0-source.zip`: the source code of everything in it.
- `SHA256SUMS.txt`: checksums of the three.

Problems, questions and ideas: please [open an issue](https://github.com/Onwcan/My-W-Compilers/issues).
