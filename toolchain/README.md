# Toolchain build (Phase 0 prototype)

This folder builds the GCC toolchain that My_W_Compilers will ship, from pinned
source tarballs, so every exe and DLL we ship can later be signed. Phase 0 tries two
ways and compares them:

| | `build-cross.sh` | `build-native.sh` |
|---|---|---|
| Runs on | Linux | Windows, in an MSYS2 UCRT64 shell |
| Method | Canadian cross: first a Linux-to-Windows cross compiler, then the Windows toolchain built with it | MSYS2's own GCC builds binutils, mingw-w64 and GCC; the new GCC then builds gdb, make and the mingw-w64 tools |
| Workflow | `.github/workflows/toolchain-cross.yml` | `.github/workflows/toolchain-native.yml` |
| Result | `mywc-toolchain-cross.zip` | `mywc-toolchain-native.zip` |

Both use the same versions (`sources.txt`) and the same configure options
(`lib/common.sh`), and both results go through the same tests
(`test/run-tests.ps1`, run by `.github/workflows/toolchain-test.yml` on a Windows
runner).

## What's in the toolchain

- GCC 16.2.0 (C, C++, LTO), POSIX threads, SEH exceptions, UCRT
- binutils 2.47
- mingw-w64 14.0.0 (headers with the `.idl` files, runtime, winpthreads) and its
  tools `gendef`, `genidl` and `widl`
- gdb 18.1 and gdbserver (without Python for now)
- GNU make 4.4.1, installed as `mingw32-make.exe`

Every component's license texts are in `share/licenses/<component>`. Most of them are
copied from the top two folder levels of each source tarball (see `install_licenses`
in `lib/common.sh`). winpthreads, gendef and genidl have theirs deeper. widl, which
comes from Wine, is LGPL-2.1-or-later and its folder has no copy of that license, so
the build adds GCC's copy of the same text.

The shipped exes and plugin DLLs are linked statically, so they need only Windows'
own DLLs. (`-static` reaches the linker through a GCC specs file, because libtool
drops a plain `-static`; see `use_static_specs` in `lib/common.sh`.)

MSYS2's GCC comes with its own zstd and libiconv. The native build keeps them out of
our exes: the cross build has neither, and we ship no license texts for them. A test
checks this.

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

## Sources

`sources.txt` lists every tarball with its download URL and SHA-256. The build
stops if a file doesn't match, or if an entry is still `TODO`. Patches, if any, go
in `patches/<name>/*.patch` and are applied in name order.

## Running a build

```
bash toolchain/build-cross.sh --sources DIR --work DIR --out DIR [--jobs N] [--offline] [--keep-build]
```

`--work` keeps a stamp for every finished step, so a rerun after a failure starts
where it stopped. Each step's output is in `WORK/logs/<step>.log`, and the step
times are in `WORK/timings.txt`.

The workflows run only when started by hand: in the Actions tab, or with
`gh workflow run toolchain-cross.yml` / `gh workflow run toolchain-native.yml`.

## Not done yet

- gdb with Python (python.org's embeddable package), for the libstdc++
  pretty-printers
- libiconv
- signing (SignPath) and the final install layout
