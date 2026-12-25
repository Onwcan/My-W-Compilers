# My_W_Compilers

[![mywc](https://github.com/Onwcan/My-W-Compilers/actions/workflows/mywc.yml/badge.svg)](https://github.com/Onwcan/My-W-Compilers/actions/workflows/mywc.yml)
[![toolchain (Linux cross build)](https://github.com/Onwcan/My-W-Compilers/actions/workflows/toolchain-cross.yml/badge.svg)](https://github.com/Onwcan/My-W-Compilers/actions/workflows/toolchain-cross.yml)
[![toolchain (native Windows build)](https://github.com/Onwcan/My-W-Compilers/actions/workflows/toolchain-native.yml/badge.svg)](https://github.com/Onwcan/My-W-Compilers/actions/workflows/toolchain-native.yml)

Easy GCC and G++ for Windows 11: one-step install, gcc-like commands, and every
security feature left on.

> [!NOTE]
> **Early development.** There is no release to download or install yet. The GCC
> toolchain is built and tested in CI. The `mywc` commands exist in a first version,
> which is being tested for the v0.1 preview.

My_W_Compilers is not a new compiler. It packages a Windows build of GCC
(MinGW-w64 with the UCRT runtime), built from source in CI, and adds two small
commands written in Rust: `mywc` for C and `mywcpp` for C++. They work like `gcc`
and `g++`, add a `run` command, and come with defaults that fix MinGW's well-known
problems.

## Why

Setting up GCC on Windows is harder than it should be:

- There are many builds and variants to choose from, and PATH is set up by hand.
- Programs need runtime DLLs, so they fail on another PC or pick up the wrong
  `libstdc++` DLL.
- Non-ASCII output comes out garbled, and tools break on user names or paths with
  non-ASCII letters.
- The default stack is small, so deep recursion crashes on Windows but not on Linux.
- A crash prints nothing, just an exit code like `-1073741819`.
- With Smart App Control on, Windows blocks freshly built programs because they
  aren't signed.

My_W_Compilers fixes these with one installer, one well-chosen GCC variant and good
defaults. It never turns off or works around a Windows security feature.

## Fully native

My_W_Compilers is a native Windows C and C++ toolchain. This is a fixed rule of the
project, and every build is tested against it:

- Every program in it is a native x64 Windows program that runs directly on Windows,
  and it builds native x64 Windows programs (GCC's name for both:
  `x86_64-w64-mingw32`).
- The C runtime is UCRT, which is part of Windows.
- Nothing else has to be installed: no WSL, Linux, MSYS2, Cygwin, Git, Python, Visual
  Studio or Visual C++ runtime.
- What doesn't come with Windows is inside the toolchain. gdb's Python, for example,
  is built into `gdb.exe`, and it ignores any other Python on the PC.

Where we build the toolchain and where you use it are two separate things:

| | Build environment | Runtime environment |
|---|---|---|
| What it is | GitHub's servers, where GCC and the other tools are compiled | your PC, where you use them |
| System | Linux for releases; Windows with MSYS2 for a second build that checks the first | Windows 11 x64 |
| Needs | a compiler, make, autoconf and other build tools | only the toolchain folder |
| Who sees it | people who work on this repository | everyone |

Compiling GCC on Linux is faster, and that is the only reason we do it. The result
contains no Linux programs and no files or folders from the build machine; the tests
check this too. If you want to build the toolchain yourself, you can do it on Windows.

## Usage

```powershell
mywc main.c -o main        # builds main.exe; every gcc flag passes through
./main                     # PowerShell and Git Bash (cmd: main)
mywc run main.c            # builds and runs in one step

mywcpp main.cpp -o main    # the same for C++
mywcpp run main.cpp
```

`run` builds into a hidden cache, skips the build when nothing changed, passes
arguments (after `--`) and input through to the program, and explains crashes instead
of printing a bare exit code. `run --debug` and `run --fast` choose how the program is
built, and `run --time` shows its time and memory.

Options that exist only in My_W_Compilers start with `--mywc-`, so they never clash with
gcc's. `mywc help` lists them, and `mywc doctor` checks your setup: PATH, other GCCs and
Smart App Control.

## Planned features

- Install with winget, a signed `setup.exe` or a portable zip, without admin rights.
- Programs link the runtime statically, so they run on other PCs without extra DLLs.
- UTF-8 throughout: console output, and file names and paths with any letters.
- A 256 MB stack in every build.
- `mywc init vscode` sets up building, running and gdb debugging in VS Code.
- Always the latest stable GCC, updated with `mywc update`.
- Works in PowerShell, Windows Terminal, cmd, Git Bash and VS Code.

## Security and signing

Smart App Control in Windows 11 blocks new programs that aren't signed with a
publicly trusted certificate. My_W_Compilers keeps every security feature on and
deals with this openly:

- Every file we ship will be signed, using free code signing for open-source
  projects.
- If you already have a code-signing certificate, `mywc` signs every program you
  build with it.
- If you don't, `mywc` explains what Smart App Control does when it blocks a program,
  and what your options are. It never asks you to buy a certificate.

## Status

Work on v0.1 is under way. The prototype stage before it tested Windows' security
features, toolchain options and build times; its result is the toolchain build in this
repository.

| Milestone | What it brings |
|---|---|
| v0.1 | First preview for early testers: the `mywc` front-end with our own GCC build, unsigned |
| v1.0 | Every file signed, the installer and the winget package |
| v1.1 | `watch`, safety checks (`--check`), project templates, Scoop and Chocolatey |

## The toolchain

The GCC toolchain is built from pinned, checksummed source tarballs. Our releases
come from a cross build on Linux. A second build on Windows, with MSYS2, checks it
and is there for anyone who wants to build from source on Windows. Both run on GitHub
Actions, and their results go through the same tests on Windows.

- GCC 16.2.0 (C, C++, LTO), POSIX threads, SEH exceptions, UCRT
- binutils 2.47
- mingw-w64 14.0.0, with its tools gendef, genidl and widl
- gdb 18.1 with Python 3.14.11 built in, and gdbserver. gdb shows C++ library types
  such as `std::string`, `std::vector` and `std::map` as readable values.
- GNU make 4.4.1

Every exe it ships needs only Windows' own DLLs and has a UTF-8 manifest. Details,
and how to run a build: [toolchain/README.md](toolchain/README.md).

## The front-end

`mywc.exe` is a small Rust program without other dependencies. It adds its defaults to
your command line and starts the GCC of its own toolchain folder, never another one on
PATH. `mywcpp.exe` is the same program under another name.

CI builds and tests every change to it and puts it together with the newest toolchain into
one zip. To do the same on your PC, you need Rust and an unpacked toolchain:

```powershell
cargo build --release
./packaging/make-zip.ps1 -Toolchain C:\t\mingw64 -Mywc target\release\mywc.exe -Out C:\t\out
./tests/run-tests.ps1 -Install C:\t\out\My_W_Compilers -Work C:\t\work
```

## Repository layout

```
crates/mywc/         the front-end: mywc and mywcpp
resources/           files that mywc links into programs: UTF-8 manifest, console setup
packaging/           puts mywc and the toolchain together into the zip
tests/               tests of the finished folder, with sample programs
toolchain/           the GCC toolchain build: scripts, pinned sources, patches, tests
.github/workflows/   CI: mywc (on every change and after a toolchain build) and the two
                     toolchain builds (by hand)
LICENSE              Apache License 2.0
```

## Contributing

The project is at an early stage. Issues with ideas, questions, or MinGW problems
you've run into are welcome. Please open an issue before you start work on a pull
request. Code, comments and docs are in English.

## License

My_W_Compilers' own code is licensed under the [Apache License 2.0](LICENSE). Files
that end up inside the programs you build, such as the default manifest, use
[0BSD](https://spdx.org/licenses/0BSD.html) instead, so you never need to ship our
notice. Each of them says so in an SPDX line.

The toolchain keeps its components' own licenses: GPL-3.0-or-later for GCC, binutils,
gdb, make, gendef and genidl, LGPL-2.1-or-later for widl, PSF-2.0 for Python, and
permissive licenses for the mingw-w64 headers and runtime. Their texts ship in the
toolchain's `share/licenses` folder. Programs you compile are not bound by the GPL,
thanks to the GCC Runtime Library Exception. They may contain winpthreads (mingw-w64's
POSIX thread library), whose MIT-style license asks for its short notice to ship with
the program; `mywc notices` will write that file for you.
