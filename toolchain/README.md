# Toolchain build

This folder builds the GCC toolchain that My_W_Compilers ships, from pinned
source tarballs. There are two builds:

| | `build-cross.sh` | `build-native.sh` |
|---|---|---|
| Role | primary: makes our releases | second build: checks the primary one, and builds from source on Windows |
| Runs on | Linux | Windows, in an MSYS2 UCRT64 shell |
| Method | Canadian cross: first a Linux-to-Windows cross compiler, then the Windows toolchain built with it | MSYS2's own GCC builds binutils, mingw-w64 and GCC; the new GCC then builds Python, gdb, make and the mingw-w64 tools |
| Workflow | `.github/workflows/toolchain-cross.yml` | `.github/workflows/toolchain-native.yml` |
| Result | `mywc-toolchain-cross.zip` | `mywc-toolchain-native.zip` |

Both use the same versions (`sources.txt`) and the same configure options
(`lib/common.sh`), and both results go through the same tests
(`test/run-tests.ps1`, run by `.github/workflows/toolchain-test.yml` on a Windows
runner).

## Build environment and runtime environment

Both builds make the same thing: a toolchain that runs on Windows and nowhere else.
Linux and MSYS2 are only build environments, and nothing from them may reach the
result. These rules are fixed, and `test/run-tests.ps1` checks each build against
them:

| Rule | How the build does it | Test |
|---|---|---|
| Host and target are `x86_64-w64-mingw32` | `--host` and `--target` everywhere; shell scripts and other Unix files are removed (`remove_unix_files`) | only native x64 Windows programs |
| Only Windows 11's own DLLs are needed | exes and plugin DLLs are linked statically (`use_static_specs`) | no DLLs needed besides Windows 11 and ours; shipped exes are static |
| UCRT is the C runtime | `--with-default-msvcrt=ucrt` | the same two tests: they don't allow `msvcrt.dll` |
| No other compiler's files are used | GCC's fixed `/mingw` folder is patched to our own prefix, and ld has no built-in folders | gcc and ld search only the toolchain |
| No traces of the build machine | folder names are mapped away (`use_path_maps`), MSYS2 leaves `-D` options alone (`build-native.sh`), libtool's `.la` files are removed | no traces of the build machine; no libiconv or zstd from the build PC |
| A program stays the same file until its code changes | a fixed build time in all of them (`SOURCE_DATE_EPOCH` in `lib/common.sh`) | every program has the fixed build time |
| gdb brings its own Python | a static library inside `gdb.exe`, cut off from other Pythons by a patch | gdb Python works and uses only the toolchain |

The fixed build time is there for virus scanners. They are strict with new, rare files, and
a scanner once took a fresh `windres.exe` for malware. With the real build time, every
build would make new files even when nothing in them changed. Two builds on different
systems can still differ, mostly in the compilers themselves.

`gcc.exe` and `g++.exe` themselves keep GCC's normal behavior and link the runtime
DLLs (in `bin`) unless they get `-static`. `mywc` and `mywcpp` pass `-static` by
default, so the programs they build need no extra DLLs either.

Three patches let the tools work in folders with spaces in their paths, such as
`C:\Users\John Smith`: without them, `gcc.exe` and `g++.exe` can't link when the
toolchain is in one (`patches/gcc/0002`), also with `-flto=auto` and `make` on PATH,
which is what CMake projects with link-time optimization use (`patches/gcc/0003`; it
also fixes this for apostrophes, as in `C:\Users\O'Brien`), and `windres` can't read
some `.rc` files (`patches/binutils/0001`). The tests run all of them from such a folder.

One patch is mingw-w64's own, from after its version 14.0.0 (`patches/mingw-w64/0001`): C23's
`nullptr_t` and `unreachable()` were missing, and C23 is GCC's default for C.

Another one closes a gap of the Linux build (`patches/gcc/0004`): GCC's configure script
looks for `timespec_get` on Windows only in a native build, and without it C++17's
`std::timespec_get` is missing.

## What's in the toolchain

- GCC 16.2.0 (C, C++, LTO), POSIX threads, SEH exceptions, UCRT
- binutils 2.47
- mingw-w64 14.0.0 (headers with the `.idl` files, runtime, winpthreads) and its
  tools `gendef`, `genidl` and `widl`
- gdb 18.1 with Python 3.14.11 built in, and gdbserver
- GNU make 4.4.1, installed as `mingw32-make.exe`
- libiconv 1.19.1, inside GCC's programs and gdb (see below)

Every component's license texts are in `share/licenses/<component>`. Most of them are
copied from the top two folder levels of each source tarball (see `install_licenses`
in `lib/common.sh`). winpthreads, gendef, genidl and parts of Python have theirs
deeper. widl, which comes from Wine, is LGPL-2.1-or-later and its folder has no copy of
that license, so the build adds GCC's copy of the same text.

The shipped exes and plugin DLLs are linked statically, so they need only Windows'
own DLLs. (`-static` reaches the linker through a GCC specs file, because libtool
drops a plain `-static`; see `use_static_specs` in `lib/common.sh`.)

GCC and gdb convert text with GNU libiconv. Without it, gdb can't show `wchar_t` and
`char16_t` text, and GCC can't read source files in old encodings
(`-finput-charset=CP1252`). It is linked statically into these programs only. The
libraries for users' programs don't use it, so nothing that users build needs it; a test
checks this.

MSYS2's GCC comes with its own zstd and libiconv. The native build keeps them out of
our exes: the cross build has no zstd, and libiconv is the one from `sources.txt` in both
builds. A test checks this too.

Every shipped exe gets a UTF-8 manifest (`manifest/utf8.manifest`), so it handles
paths with letters outside the Windows ANSI code page. The build links it in as
`default-manifest.o` from a `-B` folder (see `manifest_ldflags`), the same way for
binutils, GCC, gdb, make and the mingw-w64 tools. GCC's own UTF-8 manifest, which
covers only the driver and the compilers, is turned off
(`--disable-win32-utf8-manifest`).

Programs built with the toolchain get a default manifest
(`manifest/default.manifest`): Windows 10/11 compatibility, long paths, and no
elevation. mingw-w64 doesn't ship one, so the build makes its own.

The static libraries that users' programs link (`libstdc++.a`, `libgcc.a`,
mingw-w64's libraries, ...) ship without debug info, as WinLibs ships libstdc++.
This makes them much smaller (`libstdc++.a`: 7.8 MB instead of 38.9 MB). Users' own
`-g` builds still have full debug info for their code and for the template code from
the C++ headers.

## Python in gdb

gdb runs Python scripts, and GCC's pretty-printers for the C++ standard library are
written in Python. We build this Python ourselves, from CPython's source plus the
MinGW port that MSYS2 maintains (`patches/python`). Python from python.org needs
Microsoft's `vcruntime140.dll`: a clean Windows 11 doesn't have it, and the GPL doesn't
let us ship it with gdb.

- Python and all its modules are inside `gdb.exe`. The standard library is in
  `lib/python3.14`, precompiled so that gdb starts fast. There is no `python.exe`.
- Modules that need other libraries are left out: `ssl`, `sqlite3`, `ctypes`,
  `tkinter`, `curses`, `readline`, `zlib`, `bz2`, `lzma` and `zstd`.
- gdb's Python ignores `PYTHONHOME`, `PYTHONPATH` and packages installed for other
  Pythons (`patches/gdb/0001`), because they can stop it from starting.
- `gdb/gdbinit.py`, which gdb runs at start-up, turns the pretty-printers on. GCC's own
  way works only for programs that use `libstdc++-6.dll`. It also sets
  `target-charset` to UTF-8, which is what GCC writes into programs.

gdb also uses a library that Python brings along: expat, which reads XML. Windows' list of the
DLLs in a program reaches gdb in that form, so without it breakpoints in a DLL don't work.

## Sources

`sources.txt` lists every tarball with its SHA-256 and one or more download addresses,
which are tried in order. The build stops if a file doesn't match, or if an entry is
still `TODO`. Patches are in `patches/<name>/*.patch` and are applied in name order;
each one starts with the reason for it.

## Running a build

```
bash toolchain/build-cross.sh --sources DIR --work DIR --out DIR [--jobs N] [--offline] [--keep-build]
```

`--work` keeps a stamp for every finished step, so a rerun after a failure starts
where it stopped. Each step's output is in `WORK/logs/<step>.log`, and the step
times are in `WORK/timings.txt`.

The workflows run only when started by hand: in the Actions tab, or with
`gh workflow run toolchain-cross.yml` / `gh workflow run toolchain-native.yml`. After a
successful Linux build on `main`, the `mywc` workflow starts by itself and tests the
new toolchain together with `mywc`.

## Testing a release candidate

The CI runners are Windows Server machines with many developer tools installed. A
release candidate also has to pass on a clean Windows 11, where anything we forgot to
include would be missing:

1. Start a fresh Windows 11 x64, for example a new virtual machine, with its default
   security settings. Install nothing.
2. Copy the zip and the installer of the draft release and this repository's `tests` and
   `toolchain/test` folders to it.
3. Run the tests in the PowerShell that comes with Windows:

   ```powershell
   powershell -ExecutionPolicy RemoteSigned -File tests\test-release.ps1 -Zip My_W_Compilers-0.3.0-x64.zip -Setup My_W_Compilers-0.3.0-x64-setup.exe -Out C:\t
   ```

This runs the tests of the installer, the toolchain tests with `-CleanPC`, the `mywc` tests and
the tests of projects, and writes the outcome to `C:\t\result.txt`. The last ones need the
internet, because `mywc` downloads CMake and Ninja there. The installer is installed and uninstalled there
without its pages, so start it once by hand afterwards and look at them. `-CleanPC` makes the
run fail if the PC isn't clean: other compilers, MSYS2, Cygwin, a WSL distribution, Python,
Git or the Visual C++ runtime.

Smart App Control stays as it is. Where it is on, which includes Windows Sandbox on such a
PC, it blocks unsigned builds, and only a signed release candidate can be tested.

To test a toolchain zip without `mywc`:

```powershell
powershell -ExecutionPolicy RemoteSigned -File test\run-tests.ps1 -Toolchain C:\t\mingw64 -Work C:\t\work -CleanPC
```

## Not done yet

- signing (SignPath) and the final install layout
