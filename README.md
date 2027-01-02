# My_W_Compilers

[![mywc](https://github.com/Onwcan/My-W-Compilers/actions/workflows/mywc.yml/badge.svg)](https://github.com/Onwcan/My-W-Compilers/actions/workflows/mywc.yml)
[![toolchain (Linux cross build)](https://github.com/Onwcan/My-W-Compilers/actions/workflows/toolchain-cross.yml/badge.svg)](https://github.com/Onwcan/My-W-Compilers/actions/workflows/toolchain-cross.yml)
[![toolchain (native Windows build)](https://github.com/Onwcan/My-W-Compilers/actions/workflows/toolchain-native.yml/badge.svg)](https://github.com/Onwcan/My-W-Compilers/actions/workflows/toolchain-native.yml)

Easy GCC and G++ for Windows 11: one-step install, gcc-like commands, and every
security feature left on.

> [!NOTE]
> **v1.0 is on its way to the Microsoft Store.** Until its page opens, the newest version is the
> preview v0.3 on the [Releases page](https://github.com/Onwcan/My-W-Compilers/releases). That one
> isn't signed, so it works reliably only on PCs where Smart App Control is already off.

My_W_Compilers is not a new compiler. It packages a Windows build of GCC
(MinGW-w64 with the UCRT runtime), built from source in CI, and adds two small
commands written in Rust: `mywc` for C and `mywcpp` for C++. They work like `gcc`
and `g++`, add a `run` command and commands for projects with several files, and come with
defaults that fix MinGW's well-known problems.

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

My_W_Compilers is made to fix these with one installer, one well-chosen GCC variant and
good defaults. It never turns off or works around a Windows security feature.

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

## Install

There are two versions with the same compiler. Neither needs an administrator.

| | Microsoft Store | Installer or zip |
|---|---|---|
| Signed | yes, by Microsoft | no |
| With Smart App Control on | works | Windows blocks parts of it |
| Commands | `mywc` and `mywcpp`; the other tools as `mywc gcc`, `mywc make` and so on | the same, and `gcc`, `g++`, `gdb` and `make` on PATH if you want |
| For build tools that start `gcc` themselves | no, Windows doesn't allow that | yes |
| Updates | by the Store | `mywc update` |

If you aren't sure, take the one from the Store. `mywc doctor` shows whether Smart App Control is
on. Programs that you build aren't signed in either version; see
[Security and signing](#security-and-signing).

### From the Microsoft Store

Open [My_W_Compilers in the Microsoft Store](https://apps.microsoft.com/detail/9NZC81PBCH2B), or
run this:

```powershell
winget install --id 9NZC81PBCH2B --source msstore
```

Then open a new terminal and run `mywc doctor`. If you had the installer's version, uninstall that
one first.

Windows sets two more limits for apps from the Store:

- Other programs can't load DLLs from the app. So add `-static` if you build C++ with the plain
  `mywc g++`. `mywcpp` needs nothing.
- Files that the app makes directly in `%LOCALAPPDATA%` or `%APPDATA%` are hidden from other programs.
  Folders below them are fine. `mywc` says so when it happens.

### With the installer

1. Download `My_W_Compilers-<version>-x64-setup.exe` from the
   [Releases page](https://github.com/Onwcan/My-W-Compilers/releases). To check the
   download, compare the output of this command with `SHA256SUMS.txt` on the same page:

   ```powershell
   Get-FileHash .\My_W_Compilers-*-x64-setup.exe
   ```

2. Start it. It installs for your user only, and puts `mywc` and
   `mywcpp` on PATH (and `gcc`, `g++`, `gdb` and `make`, if you want). You can uninstall it in
   Windows' settings.
3. Open a new terminal and run `mywc doctor`.

`mywc` never uses another compiler of your PC, even if that one comes first on PATH. The plain
commands `gcc`, `g++`, `gdb` and `make` are different: Windows starts the first ones on PATH, and
it searches the PATH of the whole PC before yours. The installer and `mywc doctor` tell you if
other programs have these names.

There is also a zip without an installer, `My_W_Compilers-<version>-x64.zip`. Unpack it, for
example to `C:\`, and run the script `install.ps1` in it, which does the PATH step. The
`README.txt` in the zip shows the command.

Windows SmartScreen warns about new programs that aren't signed, so it can ask before the
installer starts. The checksum shows whether your file is the one from our release.

Smart App Control blocks unsigned programs, and nobody can predict which ones. Please don't
turn it off for the installer or the zip: it protects the whole PC, and the version from the
Store works with it.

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
built, and `run --time` shows its time and memory. A new header counts as a change too, if the
compiler would take it now instead of another one.

`mywc watch main.c` builds and runs again after every change of the file or its headers. It
ends the old program first, together with everything that program has started, and it starts
nothing while the code has errors. Ctrl+C ends it.

`mywc gdb main.exe` starts the toolchain's gdb. Build with `-g` first; if you forgot it, `mywc`
says so.

`mywc main.cpp util.c` builds the `.c` file as C and the other one as C++, as `gcc` does. C++ code
needs `extern "C"` in front of the declaration of a C function. `mywcpp` builds all of them as
C++, as `g++` does. With `-x`, you decide.

### DLLs

```powershell
mywc -shared parts.c -o parts.dll      # a DLL
mywc main.c parts.dll -o main          # a program that uses it
```

An import library works too: `-Wl,--out-implib,libparts.dll.a` makes one, and `-L. -lparts` finds
it. A DLL uses GCC's own DLLs, and `mywc` copies the ones it needs next to it.

If program and DLL give each other C++ objects or exceptions, build the program with
`--mywc-dynamic`. Both use one C++ library then. Without it each has its own. Classes, exceptions
and memory from the other side still work (`tests/test-programs.ps1` checks that), but an atomic
variable of 16 bytes that both change does not.

The other tools work the same way: `mywc make`, `mywc windres app.rc app.o`, `mywc objdump -d
main.exe` and so on. They find each other and GCC, also if `gcc` isn't on PATH. `mywc gcc` and
`mywc g++` start GCC itself, without [our defaults](#the-front-end). A file of yours with such
a name is `./make`. An icon or version text can go next to the code: `mywc main.c app.rc -o main`.

`mywc notices` writes `THIRD-PARTY-NOTICES.txt`, the license notices to put next to a
program that you share (see [License](#license)).

Options that exist only in My_W_Compilers start with `--mywc-`, so they never clash with
gcc's. `mywc help` lists them. `mywc doctor` checks your setup (missing programs, PATH, other GCCs,
Smart App Control, Microsoft Defender and Dev Drive) and explains what it finds.

If you build a server, Windows Firewall asks about it when it starts for the first time.
Cancel is fine when only your own PC connects to it. `mywc` never changes the firewall.

### Projects

For programs with several files, `mywc` uses [CMake](https://cmake.org) and
[Ninja](https://ninja-build.org):

```powershell
mywc new hello             # makes the folder hello with a small project
cd hello
mywc run                   # builds what changed, then starts the program
mywc test                  # builds, then runs the tests
mywc build --config release
```

`mywc new --template` shows the four templates: a console program or a static library, in C or
C++. Each has a test and works at once. `mywcpp new` starts with C++, and `--vscode` adds the
settings for VS Code. The files belong to you, without any conditions.

The commands work in every folder with a `CMakeLists.txt`, also in projects that weren't made
with `mywc`, as long as they can be built with GCC:

- Everything that `mywc` builds is in `out/mywc`. No other tool uses that folder, and git
  ignores it. The rest of the project stays as it is.
- Programs get the same defaults as with `mywc main.c`. Arguments for the program come after
  `--`, and `run` returns its exit code.
- After you move the project or change the compiler, `mywc` sets it up again by itself.
- `--config` takes `debug`, `release` or a configure preset of the project, `--target` one of
  several programs, and `-DNAME=VALUE` a setting for CMake. `mywc help` has the rest.
- `mywc watch` works for projects too.
- In a network folder such as `\\server\share`, a project needs a drive letter, because CMake and
  Ninja can't build without one. `mywc` shows the command for it. Single files work there as
  they are.
- OneDrive folders work, also with files that are only online. But OneDrive uploads what `mywc`
  builds too, so a folder outside of it saves time and traffic.

CMake and Ninja aren't part of the download. The first project asks before it gets the official
versions from GitHub (54 MB) and checks them against fixed checksums. `mywc tools install` does
the same at any time, and `mywc tools remove` deletes them. If you have CMake 3.25 and Ninja
1.11 or newer on PATH, `mywc` uses those.

`find_package` looks for libraries next to every folder on PATH, as always with CMake. So it can
find those of another compiler, such as MSYS2, and C++ libraries from there may not fit. To
ignore them, put this before `find_package` in `CMakeLists.txt`, with the folder above the other
compiler's `bin`:

```cmake
set(CMAKE_IGNORE_PREFIX_PATH "C:/msys64/ucrt64")
```

### Updates

`mywc update` downloads the installer of the newest version, checks it against the SHA-256 that
GitHub gives for it, and starts it. It never closes your programs: if `mywc` is still running
somewhere, the installer asks you to close it. A copy from the zip isn't replaced; `mywc
update` shows the address of the new version then.

Once a day, `mywc` asks GitHub whether there is a new version, and tells you in one line. It
installs nothing by itself and sends nothing about you or your programs. `mywc update off`
turns this off, and so does a checkbox in the installer. [PRIVACY.md](PRIVACY.md) has the
details.

The version from the Microsoft Store does none of this, because the Store updates it.

### Signing your programs

If you already have a certificate for signing programs, `mywc` can sign everything you build
with it. You need no other tool. You don't need a certificate to use `mywc`.

```powershell
mywc sign                  # shows your certificates
mywc sign on               # from now on, every build is signed (off: no more)
```

- The certificate has to be in Windows' certificate store for your user (Personal), or on a
  USB token that shows it there. `mywc` only reads the store. It keeps the number of the
  certificate you chose, never a key or a password.
- Nothing is signed before `mywc sign on`, because a signature shows your name to everybody
  who gets the program.
- `mywc run` signs only while Smart App Control is on. Some signing services charge for every
  signature, and `run` builds often.
- `--mywc-no-sign` leaves one build unsigned.
- `--mywc-timestamp=URL` adds a time stamp, so that the signature of a program you share stays
  valid after your certificate ends. The issuer of your certificate has the address for it. If
  the server doesn't answer, `mywc` says so and ends with an error.
- In a project, `mywc build` signs again if you chose another certificate or ask for a time
  stamp, also when there is nothing to compile. It leaves signatures alone that aren't from it.
  With `--target`, it changes only that program and the DLLs that it needs.

### VS Code

Run this once in the folder of your project:

```powershell
mywc init vscode
```

Open the folder in VS Code and install Microsoft's C/C++ extension, which VS Code offers
then. With a `.c` or `.cpp` file open:

- **Ctrl+Shift+B** builds it.
- **F5** builds and debugs it with gdb. The program runs in VS Code's terminal.
- **Terminal > Run Task > mywc: run** builds and runs it in the terminal.

In a project with a `CMakeLists.txt`, the same command (or `mywc new --vscode`) makes settings
for the whole project: **Ctrl+Shift+B** builds it, **F5** debugs one of its programs, and there
are tasks for `mywc run` and `mywc test`. Run it again after you add a program.

The settings are in `.vscode`, and you can change them as you like. They name only the
command `mywc` and no folder of your PC, so they stay right after an update and work for
everybody who gets your project. `mywc` never overwrites settings that are there already.

### Other editors

`mywc build` writes `compile_commands.json`, which tells editors how every file is compiled.
For editors that use clangd, put a file named `.clangd` into the project:

```yaml
CompileFlags:
  CompilationDatabase: out/mywc/debug
```

clangd also has to be allowed to ask our compiler where its headers are. Start it with
`--query-driver=` and the path of `toolchain\bin\g*.exe` in the folder that `mywc doctor` shows.

Windows lets other programs start only the `mywc` of the Store version and not its `gcc`. `mywc
doctor` shows the path that editors and `--query-driver=` need there. `mywc init vscode` puts it
into VS Code's settings without naming your user folder.

## Features

- From the Microsoft Store, or as an installer or a zip, without admin rights.
- Programs link the runtime statically, so they run on other PCs without extra DLLs.
- UTF-8 throughout: console output, and file names and paths with any letters.
- A 256 MB stack in every build.
- C23 and C++20 by default. With `-std=c++23` also `std::println` and stack traces, and
  `import std` if you add `-fmodules --compile-std-module`.
- Always the latest stable GCC, updated by the Store or with `mywc update`.
- Works in PowerShell, Windows Terminal, cmd, Git Bash and VS Code.

Planned: safety checks with `--check` (v1.1), and signed files in the installer and the zip.

## Security and signing

Smart App Control in Windows 11 blocks new programs that aren't signed with a
publicly trusted certificate. My_W_Compilers keeps every security feature on and
deals with this openly:

- The version in the Microsoft Store is signed by Microsoft, every program in it included. The
  installer and the zip aren't signed yet. We want to change that with free code signing for
  open-source projects.
- A signed compiler doesn't sign what you build. Your own new programs have no signature, so
  Smart App Control can still block them, whichever version you use.
- If you already have a code-signing certificate, `mywc` signs every program you
  build with it, [once you turn that on](#signing-your-programs). Smart App Control counts
  only certificates from issuers that Windows trusts, not self-made ones.
- If you don't, `mywc` explains what Smart App Control does when it blocks a program,
  and what your options are. It never asks you to buy a certificate.

## Status

v1.0.0 is the first version that isn't a preview.

| Milestone | What it brings |
|---|---|
| v0.1 | First preview for early testers: the `mywc` front-end with our own GCC build, unsigned |
| v0.2 | Second preview: installer, updates, setup for VS Code, signing with your own certificate; still unsigned. v0.2.1 fixes text in gdb, old encodings in gcc, and a page of the installer |
| v0.3 | Projects with several files: `mywc new`, `build` and `test`, with CMake and Ninja; `mywc watch`; `std::println` and C23 names work; still unsigned |
| v1.0 | The signed version in the Microsoft Store, also with winget; every tool through `mywc`, such as `mywc make`; works next to other compilers; gdb works inside DLLs |
| v1.1 | Safety checks (`--check`), Scoop and Chocolatey |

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

These are the defaults. Everything else is your command line as it is:

| What `mywc` adds | Why |
|---|---|
| `-static`, for programs | they run on other PCs without GCC's runtime DLLs |
| a UTF-8 manifest and start-up code | text and file names with any letters work |
| a stack of 256 MB, for programs | deep recursion works as on Linux |
| `-D__USE_MINGW_ANSI_STDIO=1` | `printf` follows the C standard, also for `long double` |
| `-lstdc++exp`, for C++ | `std::println`, stack traces and `import std` need it. A program without them stays the same |
| `-latomic` | atomic variables of 16 bytes need it, for example two pointers in one `std::atomic`. A program without them stays the same |

Your own options win: `mywc help` lists the options that turn a default off. `tests/test-compat.ps1`
compares both command lines, and it tests what works of C11 to C++26.

With `-static`, the linker doesn't find a DLL's import library by `-lNAME`. So `mywc` looks into your
`-L` folders, and names the file (`-l:libNAME.dll.a`), unless you or the toolchain have a static
library of that name.

CI builds and tests every change to it and puts it together with the newest toolchain into
a zip and an installer. To do the same on your PC, you need Rust, PowerShell 7 and the GitHub CLI, which
downloads the finished toolchain:

```powershell
cargo build --release
./packaging/get-toolchain.ps1 -Out C:\t\toolchain
./packaging/make-zip.ps1 -Toolchain C:\t\toolchain\mingw64 -Mywc target\release\mywc.exe -Out C:\t\out
./tests/run-tests.ps1 -Install C:\t\out\My_W_Compilers -Work C:\t\work
./tests/test-projects.ps1 -Install C:\t\out\My_W_Compilers -Work C:\t\projects
./tests/test-programs.ps1 -Install C:\t\out\My_W_Compilers -Work C:\t\programs
./tests/test-compat.ps1 -Install C:\t\out\My_W_Compilers -Work C:\t\compat
./tests/test-folders.ps1 -Install C:\t\out\My_W_Compilers -Work C:\t\folders
./tests/test-neighbours.ps1 -Install C:\t\out\My_W_Compilers -Work C:\t\neighbours
./packaging/setup/make-setup.ps1 -Folder C:\t\out\My_W_Compilers -Out C:\t\setup
```

`test-projects.ps1`, `test-folders.ps1` and `test-neighbours.ps1` download CMake and Ninja into
their work folders. `test-neighbours.ps1` puts the other compilers of the PC first on PATH.
`test-folders.ps1` tries odd names, long paths, read-only and network folders, and files that are
only in the cloud; in CI, with `-ChangeWindows`, a full disk too. The last line makes the
installer. It downloads Inno Setup, checks it, and unpacks it into the output folder.

## Repository layout

```
crates/mywc/         the front-end: mywc and mywcpp
resources/           files that mywc links into programs: UTF-8 manifest, start-up code; and
                     the compiler settings for CMake
templates/           the projects that "mywc new" makes
packaging/           puts mywc and the toolchain together into the zip; in setup/ the
                     installer, and in msix/ the package for the Microsoft Store
tests/               tests of the finished folder, with sample programs; in vscode/ a test
                     that runs inside VS Code, and in compat/ programs for each standard
benchmarks/          measures how long building takes, with gcc and with mywc
toolchain/           the GCC toolchain build: scripts, pinned sources, patches, tests
.github/workflows/   CI: mywc (on every change and after a toolchain build), and by hand
                     the two toolchain builds, the release and the measurements
PRIVACY.md           what mywc sends over the internet, and how to turn it off
LICENSE              Apache License 2.0
```

Releases are made by the `release` workflow, which is started by hand. It builds and tests
the zip and the installer, adds the source code of everything in them and the checksums,
and makes a draft. The
draft is tested on a clean Windows 11 before it is published
([how](toolchain/README.md#testing-a-release-candidate)).

## Contributing

The project is at an early stage. Issues with ideas, questions, or MinGW problems
you've run into are welcome. Please open an issue before you start work on a pull
request. Code, comments and docs are in English.

## License

My_W_Compilers' own code is licensed under the [Apache License 2.0](LICENSE). Files
that end up inside the programs you build, such as the default manifest, and the templates of
`mywc new` use [0BSD](https://spdx.org/licenses/0BSD.html) instead, so you never need to ship
our notice.

The toolchain keeps its components' own licenses: GPL-3.0-or-later for GCC, binutils,
gdb, make, gendef and genidl, LGPL-2.1-or-later for widl and libiconv, PSF-2.0 for Python, and
permissive licenses for the mingw-w64 headers and runtime. Their texts ship in the
toolchain's `share/licenses` folder. Programs you compile are not bound by the GPL,
thanks to the GCC Runtime Library Exception. They do contain small parts of mingw-w64 (its C
runtime and its thread library, winpthreads), whose permissive licenses ask for their
notices to come along. If you share a program, run `mywc notices` and put the file that it
writes, `THIRD-PARTY-NOTICES.txt`, next to the program.

CMake (BSD-3-Clause) and Ninja (Apache-2.0) come from their makers and aren't part of our
releases.
