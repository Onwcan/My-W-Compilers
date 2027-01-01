#!/usr/bin/env bash
# Shared settings and helpers for build-cross.sh and build-native.sh.
#
# Both builds use the same component versions (sources.txt) and the same configure
# options (below), so their results can be compared file by file.

set -euo pipefail

TOOLCHAIN_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TARGET=x86_64-w64-mingw32

# The compiled-in install prefix. It doesn't exist on the build machine or on users'
# PCs: GCC, binutils and gdb find their files relative to their own exe, so the
# finished folder works from any location. patches/gcc/0001 contains it too.
PREFIX=/opt/mywc

PKGVERSION=${PKGVERSION:-"My_W_Compilers"}
BUGURL="https://github.com/Onwcan/My-W-Compilers/issues"

# The build time inside every program, always the same: 2026-12-27 20:07:04 UTC. With the
# real time, every build would make new files even when nothing in them changed, and virus
# scanners would have to judge each of them again. ld and strip put it into programs, GCC
# into __DATE__ (gdb's Python has that), and the manuals show it. It is the time in the
# windres.exe that Microsoft was asked to check, so new builds make that same file. Change
# it only together with GCC's version, because that changes every program anyway.
export SOURCE_DATE_EPOCH=1798402024

# ---------------------------------------------------------------------------
# Configure options shared by both builds
# ---------------------------------------------------------------------------

BINUTILS_OPTS=(
  --target="$TARGET"
  --disable-multilib
  --disable-nls
  --disable-werror
  --enable-lto
  --enable-plugins
  --enable-deterministic-archives
  --disable-gdb
  --disable-gdbserver
  --disable-sim
  --disable-gprofng
  --with-pkgversion="$PKGVERSION"
  --with-bugurl="$BUGURL"
)

# Only for the binutils we ship: no built-in library folders. By default ld would
# search /usr/local/lib, /lib and /usr/lib, which on Windows are folders on the
# current drive. gcc passes every folder ld needs with -L.
SHIPPED_LD_OPTS=(--with-lib-path=:)

HEADERS_OPTS=(
  --with-default-msvcrt=ucrt
  --with-default-win32-winnt=0x0A00
  # Also install the .idl files (unknwn.idl, ...) that widl needs.
  --enable-idl
)

CRT_OPTS=(
  --with-default-msvcrt=ucrt
  --disable-lib32
  --enable-lib64
)

WINPTHREADS_OPTS=(
  --enable-static
  --enable-shared
)

# Converts text between character sets, as a static library in GCC's programs (for
# -finput-charset and the like) and in gdb, which can't show wchar_t text without it.
# Users' programs never get it: GCC doesn't pass --with-libiconv-prefix on to the
# libraries it builds for them.
LIBICONV_OPTS=(
  --enable-static
  --disable-shared
  --disable-nls
)

# The final GCC. Most choices match WinLibs, so the comparison shows real
# differences only. Precompiled headers are left to mywc (it builds its own).
# --enable-mingw-wildcard: programs expand wildcards such as *.txt in their own
# arguments, like on Linux (owner's decision, 2026-12-20).
GCC_OPTS=(
  --target="$TARGET"
  --enable-languages=c,c++,lto
  --enable-threads=posix
  --enable-shared
  --enable-static
  --disable-multilib
  --disable-nls
  --disable-werror
  --enable-checking=release
  --disable-win32-registry
  --enable-lto
  --enable-libgomp
  --enable-graphite
  --disable-libstdcxx-pch
  --disable-libstdcxx-debug
  --enable-libstdcxx-time
  --enable-fully-dynamic-string
  --enable-__cxa_atexit
  --disable-symvers
  --disable-rpath
  --enable-mingw-wildcard
  --with-tune=generic
  # GCC would add -static-libstdc++ -static-libgcc to its own links. g++ then
  # wraps libstdc++ in -Bstatic ... -Bdynamic, and winpthread, linked after it,
  # becomes a DLL import. The static specs file (use_static_specs) already makes
  # all three static.
  --without-static-standard-libraries
  # GCC's own UTF-8 manifest goes only into the driver and the compilers. Every
  # GCC exe gets ours instead (see manifest_ldflags), as binutils, gdb and make do.
  --disable-win32-utf8-manifest
  --with-pkgversion="$PKGVERSION"
  --with-bugurl="$BUGURL"
)

# gdb and gdbserver. gdb gets our own Python (see PYTHON_OPTS) and a start-up file that
# turns on the pretty-printers for the C++ standard library (gdb/gdbinit.py). The
# builds add --with-python=$GDB_PYTHON_CONFIG. Without expat, gdb can't read the list of
# the DLLs that a program has loaded, and so knows nothing inside a DLL. Python's source
# brings expat along (see install_python_library).
GDB_OPTS=(
  --target="$TARGET"
  --disable-nls
  --disable-werror
  --disable-sim
  --enable-gdbserver
  --disable-binutils
  --disable-ld
  --disable-gas
  --disable-gprof
  --disable-gprofng
  --with-system-gdbinit="$PREFIX/share/mywc/gdbinit.py"
  --without-guile
  --with-expat
  --without-lzma
  --without-debuginfod
  --with-pkgversion="$PKGVERSION"
  --with-bugurl="$BUGURL"
)

# The Python inside gdb: CPython's own source with the patches that MSYS2 maintains for
# GCC (patches/python), as a static library, so it becomes part of gdb.exe. Python from
# python.org needs Microsoft's vcruntime140.dll, which a clean Windows doesn't have and
# which the GPL doesn't let us ship with gdb.
PYTHON_OPTS=(
  --disable-shared
  --disable-test-modules
  --without-ensurepip
  # Never use libraries that happen to be installed on the build machine.
  --with-pkg-config=no
  # Build every module into the library: there are no .pyd files to load.
  MODULE_BUILDTYPE=static
  OPT=-DNDEBUG
)

# Python modules that need libraries we don't have, or that a debugger doesn't need.
PYTHON_LEFT_OUT=(_ssl _hashlib _sqlite3 _tkinter _ctypes _curses _curses_panel _dbm
  _gdbm readline _uuid zlib _bz2 _lzma _zstd _wmi winsound _remote_debugging)
for m in "${PYTHON_LEFT_OUT[@]}"; do PYTHON_OPTS+=("py_cv_module_$m=n/a"); done
unset m

# Parts of the standard library that don't work without those modules, or that need a
# separate python.exe.
PYTHON_LIB_LEFT_OUT=(test idlelib tkinter turtledemo turtle.py ensurepip venv
  pydoc_data curses ctypes sqlite3)

# What a program that contains libpython has to link with it: Windows' own libraries,
# and the stack size that python.exe uses.
PYTHON_LIBS="-lversion -lshlwapi -lpathcch -lbcrypt -lws2_32 -liphlpapi -lrpcrt4 -lm"
PYTHON_LIBS+=" -Wl,--stack,4194304"

MAKE_OPTS=(
  --disable-nls
  --without-guile
  --program-prefix=mingw32-
)

# mingw-w64's tools: gendef (makes .def files, and so import libraries, from
# DLLs), genidl (IDL from type libraries) and widl (compiles COM .idl files; it
# finds mingw-w64's .idl files relative to its own exe).
MINGW_TOOLS=(gendef genidl widl)

# Host programs (the exes we ship) are linked statically, so they need no DLLs
# besides Windows' own. A plain -static in LDFLAGS is not enough: libtool (used
# by binutils, gdb and GCC's LTO plugin) drops it from program links and turns
# plugin DLLs into static libraries. So -static goes in through a GCC specs file
# instead (see use_static_specs); libtool passes -specs= on unchanged.
HOST_CFLAGS="-O2"      # use_path_maps adds PATH_MAPS
HOST_LDFLAGS=""        # set by use_static_specs
TARGET_CFLAGS="-g -O2" # libraries for users' programs (GCC's default flags)
PATH_MAPS=""           # set by use_path_maps
GDB_PYTHON=""          # gdb's Python library and headers; set by parse_args
GDB_PYTHON_CONFIG=""   # tells gdb's configure about them; set by parse_args

# GMP 6.3.0 and make 4.4.1 predate C23 (GCC 15+'s default), so they are compiled as C17.
OLD_C_STD="-std=gnu17"

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------

log() { printf '==> [%s] %s\n' "$(date -u +%H:%M:%S)" "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Arguments
# ---------------------------------------------------------------------------

usage() {
  cat <<EOF
Usage: $(basename "$0") --sources DIR --work DIR --out DIR [options]

  --sources DIR   source tarballs (downloaded there unless --offline)
  --work DIR      build folder; a rerun skips the steps that already finished
  --out DIR       the finished toolchain goes to DIR/mingw64 and DIR/*.zip
  --jobs N        parallel jobs (default: all CPUs)
  --offline       never download; every tarball must already be in --sources
  --keep-build    keep each component's build folder after it is installed
EOF
}

parse_args() {
  SOURCES='' WORK='' OUT='' JOBS=$(nproc) OFFLINE=0 KEEP_BUILD=0
  while (($#)); do
    case $1 in
      --sources) SOURCES=${2:?--sources needs a folder}; shift 2 ;;
      --work) WORK=${2:?--work needs a folder}; shift 2 ;;
      --out) OUT=${2:?--out needs a folder}; shift 2 ;;
      --jobs) JOBS=${2:?--jobs needs a number}; shift 2 ;;
      --offline) OFFLINE=1; shift ;;
      --keep-build) KEEP_BUILD=1; shift ;;
      -h | --help) usage; exit 0 ;;
      *) usage >&2; die "unknown option: $1" ;;
    esac
  done
  local d
  for d in "$SOURCES" "$WORK" "$OUT"; do
    [[ $d == /* ]] || { usage >&2; die "--sources, --work and --out need absolute paths"; }
    [[ $d != *[[:space:]]* ]] || die "paths with spaces are not supported: $d"
  done
  mkdir -p "$SOURCES" "$WORK"/{build,src,logs,stamps} "$OUT"
  GDB_PYTHON=$WORK/gdb-python
  GDB_PYTHON_CONFIG=$GDB_PYTHON/python-config.sh
  : >>"$WORK/timings.txt"
}

# ---------------------------------------------------------------------------
# Source list
# ---------------------------------------------------------------------------

# Reads one entry of sources.txt into SRC_VERSION, SRC_FILE, SRC_SHA256, SRC_URL.
src_entry() {
  local name=$1 n v f s u
  while read -r n v f s u; do
    u=${u%$'\r'}
    [[ -z $n || $n == \#* ]] && continue
    if [[ $n == "$name" ]]; then
      SRC_VERSION=$v SRC_FILE=$f SRC_SHA256=$s SRC_URL=$u
      return 0
    fi
  done <"$TOOLCHAIN_DIR/sources.txt"
  die "sources.txt has no entry for '$name'"
}

src_names() { awk '!/^[[:space:]]*#/ && NF { print $1 }' "$TOOLCHAIN_DIR/sources.txt"; }

# Prints the folder a source tarball unpacks to.
src() {
  src_entry "$1"
  printf '%s/src/%s\n' "$WORK" "${SRC_FILE%.tar.*}"
}

sha256_of() { sha256sum "$1" | cut -d' ' -f1; }

# Makes sure one tarball is in $SOURCES and matches its pinned SHA-256.
fetch_one() {
  src_entry "$1"
  local path=$SOURCES/$SRC_FILE got url
  if [[ ! -f $path ]]; then
    ((OFFLINE)) && die "$SRC_FILE is missing from $SOURCES (offline mode)"
    for url in $SRC_URL; do
      log "download $url"
      if curl --fail --location --silent --show-error --connect-timeout 30 \
        --retry 3 --retry-delay 10 --proto '=https' --proto-redir '=https' --tlsv1.2 \
        --output "$path.part" "$url"; then
        mv "$path.part" "$path"
        break
      fi
    done
    [[ -f $path ]] || die "could not download $SRC_FILE"
  fi
  got=$(sha256_of "$path")
  if [[ $SRC_SHA256 == TODO ]]; then
    die "$SRC_FILE has no pinned SHA-256 in sources.txt (the file's SHA-256 is $got). Check the file against its publisher's checksum or signature first, then pin it."
  fi
  [[ $got == "$SRC_SHA256" ]] || die "$SRC_FILE: SHA-256 mismatch (expected $SRC_SHA256, got $got)"
  log "ok $SRC_FILE"
}

fetch_all() {
  local n
  for n in $(src_names); do fetch_one "$n"; done
}

# Unpacks one tarball into $WORK/src and applies patches/<name>/*.patch in order.
extract_one() {
  local name=$1 dir p
  dir=$(src "$name")
  [[ -e $WORK/stamps/extract-$name ]] && return 0
  src_entry "$name"
  rm -rf "$dir"
  tar -xf "$SOURCES/$SRC_FILE" -C "$WORK/src"
  [[ -d $dir ]] || die "unpacking $SRC_FILE did not create $dir"
  for p in "$TOOLCHAIN_DIR/patches/$name"/*.patch; do
    [[ -e $p ]] || continue
    log "patch $name: $(basename "$p")"
    patch -d "$dir" -p1 --forward --batch --binary <"$p"
  done
  # The Python patches change configure.ac.
  if [[ $name == python ]]; then (cd "$dir" && autoconf -f); fi
  touch "$WORK/stamps/extract-$name"
}

extract_all() {
  local n
  for n in $(src_names); do extract_one "$n"; done
}

# ---------------------------------------------------------------------------
# Build steps
# ---------------------------------------------------------------------------

# step NAME FUNCTION [ARGS...]
# Runs FUNCTION once: its output goes to logs/NAME.log, its time to timings.txt,
# and a stamp makes a rerun skip it. On failure, the end of the log is shown.
step() {
  local name=$1 t0 rc
  shift
  if [[ -e $WORK/stamps/$name ]]; then
    log "skip $name (already done)"
    return 0
  fi
  log "start $name"
  t0=$SECONDS
  set +e
  (
    set -euo pipefail
    "$@"
  ) >"$WORK/logs/$name.log" 2>&1
  rc=$?
  set -e
  if ((rc != 0)); then
    tail -n 150 "$WORK/logs/$name.log" >&2
    die "$name failed (exit $rc); full log: $WORK/logs/$name.log"
  fi
  printf '%-22s %6d\n' "$name" $((SECONDS - t0)) >>"$WORK/timings.txt"
  touch "$WORK/stamps/$name"
  log "done $name ($((SECONDS - t0)) s)"
}

# Starts an empty build folder for one component and enters it.
fresh_build_dir() {
  local d=$WORK/build/$1
  rm -rf "$d"
  mkdir -p "$d"
  cd "$d"
}

# Prints a component's source folder relative to the current (build) folder.
srcdir_of() { realpath --relative-to="$PWD" "$(src "$1")"; }

# Removes a component's build folder once it is installed (saves disk space in CI).
drop_build_dir() {
  ((KEEP_BUILD)) && return 0
  rm -rf "${WORK:?}/build/$1"
}

# ---------------------------------------------------------------------------
# UTF-8 manifest for every shipped exe
# ---------------------------------------------------------------------------

# GCC links default-manifest.o into every exe and looks for it in -B folders
# first. Putting our UTF-8 manifest there under that name replaces the default
# one (the same method mywc uses for users' programs). Every component's host
# programs are linked this way, so they all handle paths with letters outside
# the Windows ANSI code page. DLLs (-shared) get no default manifest.
make_manifest_dir() {
  local windres=$1 out=$WORK/manifest
  mkdir -p "$out"
  (cd "$TOOLCHAIN_DIR/manifest" &&
    "$windres" --input=utf8-manifest.rc --output-format=coff \
      --output="$out/default-manifest.o")
}

# manifest_ldflags [DIR]: LDFLAGS for host programs. DIR is $WORK as the host
# compiler sees it (default: $WORK).
manifest_ldflags() { printf '%s -B%s/manifest/' "$HOST_LDFLAGS" "${1:-$WORK}"; }

# use_static_specs DIR: writes $WORK/static.specs and sets HOST_LDFLAGS to use it.
# DIR is $WORK as the host compiler sees it. The file's self_spec adds -static to
# every gcc/g++ call that reads it, so programs get static libgcc, libstdc++ and
# winpthread, and plugin DLLs (built with -shared) need no runtime DLLs either.
use_static_specs() {
  printf '*self_spec:\n+ %%{!static:-static}\n\n' >"$WORK/static.specs"
  HOST_LDFLAGS="-specs=$1/static.specs"
}

# use_path_maps DIR: keeps the build machine's folders out of everything we ship.
# Without it, assertion messages and debug info contain paths such as
# /home/runner/work/... DIR is $WORK as the host compiler sees it.
use_path_maps() {
  PATH_MAPS="-ffile-prefix-map=$1/src/= -ffile-prefix-map=$1/build/="
  HOST_CFLAGS+=" $PATH_MAPS"
  TARGET_CFLAGS+=" $PATH_MAPS"
}

# hide_build_options: run in GCC's build folder. "gcc -v" prints the configure line,
# with the build machine's type and folders. This replaces it with the options that
# describe the compiler (share/mywc/toolchain-info.txt says how it was built).
hide_build_options() {
  local o line=configure
  make configure-gcc
  for o in --host="$TARGET" --prefix="$PREFIX" "${GCC_OPTS[@]}"; do
    [[ $o == *[[:space:]]* ]] && o="'$o'"
    line+=" $o"
  done
  {
    printf 'static const char configuration_arguments[] = "%s";\n' "$line"
    grep -v '^static const char configuration_arguments' gcc/configargs.h
  } >gcc/configargs.h.new
  mv gcc/configargs.h.new gcc/configargs.h
}

# check_std_module ROOT: "import std" needs the source of the modules std and std.compat. If
# GCC can't compile them while it is built, it installs empty files instead and goes on.
check_std_module() {
  local m
  for m in std std.compat; do
    grep -q "^export module $m;" "$1"/include/c++/*/bits/"$m.cc" ||
      die "the source of the C++ module $m is empty; the reason is in GCC's log, before \"Cannot compile\""
  done
}

# install_default_manifest WINDRES LIBDIR: builds the default-manifest.o that GCC
# links into every program. mingw-w64 doesn't ship one (WinLibs and MSYS2 take it
# from a separate project), so the toolchain makes its own.
install_default_manifest() {
  local windres=$1 libdir=$2
  mkdir -p "$libdir"
  (cd "$TOOLCHAIN_DIR/manifest" &&
    "$windres" --input=default-manifest.rc --output-format=coff \
      --output="$libdir/default-manifest.o")
}

# Puts GCC's runtime DLLs next to gcc.exe, where dynamically linked programs find
# them. (The Canadian cross installs libgcc_s_seh-1.dll in lib.)
collect_runtime_dlls() {
  local root=$1 f
  for f in "$root"/lib/*.dll; do
    if [[ -e $f ]]; then mv "$f" "$root/bin/"; fi
  done
  for f in "$root/$TARGET"/bin/*.dll; do
    if [[ -e $f && ! -e $root/bin/${f##*/} ]]; then cp "$f" "$root/bin/"; fi
  done
}

# ---------------------------------------------------------------------------
# Python for gdb
# ---------------------------------------------------------------------------

# "3.14" for version 3.14.11.
python_series() { src_entry python && printf '%s\n' "${SRC_VERSION%.*}"; }

# install_python_library DIR: run in Python's build folder. Installs the static
# library, its headers and the script that gdb's configure asks for compiler options.
# DIR is $GDB_PYTHON as the host compiler sees it.
install_python_library() {
  local dir=$1 series f name libs=''
  series=$(python_series)
  rm -rf "$GDB_PYTHON"
  mkdir -p "$GDB_PYTHON/lib"
  cp "libpython$series.a" "$GDB_PYTHON/lib/"
  # The code that some modules bring along (libmpdec for decimal, expat for XML, HACL*
  # for hashes) is in libraries of its own.
  while IFS= read -r f; do
    cp "$f" "$GDB_PYTHON/lib/"
    name=${f##*/lib}
    libs+=" -l${name%.a}"
  done < <(find Modules -name 'lib*.a' | sort)
  libs="-lpython$series -Wl,--start-group$libs -Wl,--end-group $PYTHON_LIBS"
  cp -R "$(src python)/Include" "$GDB_PYTHON/include"
  cp pyconfig.h "$GDB_PYTHON/include/"
  # expat for gdb itself, in a folder of its own, away from Python's many headers.
  mkdir -p "$GDB_PYTHON/expat/include" "$GDB_PYTHON/expat/lib"
  for f in expat.h expat_external.h pyexpatns.h; do
    cp "$(src python)/Modules/expat/$f" "$GDB_PYTHON/expat/include/"
  done
  cp "$GDB_PYTHON/lib/libexpat.a" "$GDB_PYTHON/expat/lib/"
  # gdb's configure runs this as: SCRIPT .../python-config.py --OPTION. With the
  # exec-prefix, gdb looks for lib/pythonX.Y next to its own bin folder.
  cat >"$GDB_PYTHON_CONFIG" <<EOF
#!/bin/sh
case \$2 in
  --includes) echo "-I$dir/include" ;;
  --ldflags) echo "-L$dir/lib $libs" ;;
  --exec-prefix) echo "$PREFIX" ;;
  *) exit 1 ;;
esac
EOF
  chmod +x "$GDB_PYTHON_CONFIG"
}

# install_python_stdlib ROOT: Python's standard library, without the parts that can't
# work in gdb. It goes to lib/pythonX.Y, where gdb's Python looks for it.
install_python_stdlib() {
  local root=$1 dir n
  dir=$root/lib/python$(python_series)
  rm -rf "$dir"
  mkdir -p "$root/lib"
  cp -R "$(src python)/Lib" "$dir"
  for n in "${PYTHON_LIB_LEFT_OUT[@]}"; do rm -rf "${dir:?}/$n"; done
  find "$dir" -name __pycache__ -type d -prune -exec rm -rf {} +
  # Python warns at start-up when this folder is missing.
  mkdir -p "$dir/lib-dynload"
  echo "Python looks for .pyd modules here. All of gdb's modules are inside gdb.exe." \
    >"$dir/lib-dynload/README.txt"
  # The sysconfig module reads this file. The original lists the build machine's
  # compiler and folders, for building extension modules; gdb's Python has no use for
  # that.
  echo "build_time_vars = {}" >"$dir/_sysconfigdata__win32_.py"
}

# compile_python_files ROOT PYTHON [ENV OPTIONS...]: precompiles every Python file, so
# that gdb starts fast even when it can't write to its own folder. "unchecked-hash"
# files stay valid whatever date the unpacked files get. Runs inside ROOT, so the
# compiled files contain relative paths only. In the native build, PYTHON itself runs
# from ROOT's library: -B stops it from saving the modules it loads with full paths,
# and -f replaces any compiled file that is already there.
compile_python_files() {
  local root=$1 python=$2
  shift 2
  (cd "$root" && env "$@" "$python" -B -m compileall -f -q \
    --invalidation-mode unchecked-hash \
    "lib/python$(python_series)" share/gdb/python share/gcc-*/python)
}

# ---------------------------------------------------------------------------
# Finishing the toolchain
# ---------------------------------------------------------------------------

# strip_binaries STRIP DIR: strips every exe and dll under DIR.
strip_binaries() {
  local strip=$1 root=$2 f
  while IFS= read -r -d '' f; do
    "$strip" --strip-unneeded "$f"
  done < <(find "$root" -type f \( -iname '*.exe' -o -iname '*.dll' \) -print0)
}

# strip_static_libs STRIP DIR: removes the debug info from every static library and
# start-up object under DIR, as WinLibs does for libstdc++ (libstdc++.a: 38.9 MB ->
# 7.8 MB; all libraries: 215 MB -> 151 MB). Users' own -g builds keep their debug
# info, also for the template code from the C++ headers.
strip_static_libs() {
  local strip=$1 root=$2
  find "$root" -type f \( -name '*.a' -o -name '*.o' \) \
    -exec "$strip" --strip-debug --enable-deterministic-archives {} +
}

# remove_unix_files DIR: removes installed files that are no use on Windows, so that
# everything we ship runs natively:
#   - shell scripts (gdb-add-index, gstack, and GCC's install-tools with fixincl.exe,
#     which needs a shell and sed)
#   - libtool's .la files, which only contain folders of the build machine
#   - gdb's settings and system call lists for Linux and BSD programs
#   - GCC's script that loads the pretty-printers; gdb/gdbinit.py replaces it
remove_unix_files() {
  local root=$1
  rm -f "$root/bin/gdb-add-index" "$root/bin/gstack" "$root/bin/gcore"
  rm -rf "$root"/lib/gcc/*/*/install-tools "$root"/libexec/gcc/*/*/install-tools
  rm -rf "$root/share/gdb/system-gdbinit" "$root/share/gdb/syscalls"
  rm -f "$root"/lib/*-gdb.py
  find "$root" -type f -name '*.la' -delete
}

# install_gdbinit ROOT: gdb's start-up file.
install_gdbinit() {
  mkdir -p "$1/share/mywc"
  cp "$TOOLCHAIN_DIR/gdb/gdbinit.py" "$1/share/mywc/gdbinit.py"
}

install_licenses() {
  local root=$1 n s f rel dest
  for n in $(src_names); do
    s=$(src "$n")
    dest=$root/share/licenses/$n
    mkdir -p "$dest"
    while IFS= read -r -d '' f; do
      rel=${f#"$s"/}
      cp "$f" "$dest/${rel//\//_}"
    done < <(find "$s" -maxdepth 2 -type f \( -name 'COPYING*' -o -name 'LICENSE*' \
      -o -name 'COPYRIGHT*' -o -name 'DISCLAIMER*' \) -print0)
  done
  cp "$(src mingw-w64)/mingw-w64-libraries/winpthreads/COPYING" \
    "$root/share/licenses/mingw-w64/winpthreads_COPYING"
  # mingw-w64's tools: gendef and genidl are GPL-3.0-or-later (their own COPYING).
  # widl comes from Wine and is LGPL-2.1-or-later; its folder has no copy of that
  # license, so GCC's copy of the same text goes with it.
  cp "$(src mingw-w64)/mingw-w64-tools/gendef/COPYING" "$root/share/licenses/mingw-w64/gendef_COPYING"
  cp "$(src mingw-w64)/mingw-w64-tools/genidl/COPYING" "$root/share/licenses/mingw-w64/genidl_COPYING"
  cp "$(src gcc)/COPYING.LIB" "$root/share/licenses/mingw-w64/widl_COPYING.LIB"
  # Code from other projects inside Python (expat, libmpdec, HACL*, mimalloc, ...).
  cp "$(src python)/Doc/license.rst" "$root/share/licenses/python/included-software.rst"
  cp "$(src python)/Modules/expat/COPYING" "$root/share/licenses/python/expat_COPYING"
}

# write_info ROOT KIND HOST_COMPILER_DESCRIPTION
write_info() {
  local root=$1 kind=$2 hostcc=$3 f n
  f=$root/share/mywc/toolchain-info.txt
  mkdir -p "${f%/*}"
  {
    echo "My_W_Compilers toolchain"
    echo "build kind:     $kind"
    echo "built (UTC):    $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "program time:   $(date -u -d "@$SOURCE_DATE_EPOCH" +%Y-%m-%dT%H:%M:%SZ) (always the same, see lib/common.sh)"
    echo "build machine:  $(uname -srm)"
    echo "build compiler: $hostcc"
    echo "git commit:     ${GITHUB_SHA:-unknown}"
    echo
    echo "components (name, version, SHA-256 of the source tarball):"
    for n in $(src_names); do
      src_entry "$n"
      printf '  %-10s %-8s %s\n' "$n" "$SRC_VERSION" "$SRC_SHA256"
    done
    echo
    echo "step times (seconds):"
    sed 's/^/  /' "$WORK/timings.txt"
  } >"$f"
}

# Lists which exes carry the UTF-8 code page manifest.
report_manifests() {
  local root=$1 f
  echo "UTF-8 manifest (activeCodePage) in shipped exes:"
  while IFS= read -r -d '' f; do
    if grep -q 'activeCodePage' "$f"; then
      echo "  yes  ${f#"$root"/}"
    else
      echo "  no   ${f#"$root"/}"
    fi
  done < <(find "$root/bin" "$root/libexec" -type f -iname '*.exe' -print0 | sort -z)
}

# Moves the installed tree from DESTDIR + PREFIX to OUT/mingw64. The toolchain
# is relocatable, so the move changes nothing inside it.
finish_layout() {
  rm -rf "${OUT:?}/mingw64"
  mv "$OUT$PREFIX" "$OUT/mingw64"
  rmdir -p "$(dirname "$OUT$PREFIX")" 2>/dev/null || true
}

# package_zip PARENT ZIP_NAME: zips PARENT/mingw64. Symlinks are stored as the
# files they point to, since Windows can't use them from a zip.
package_zip() {
  local parent=$1 name=$2
  rm -f "${parent:?}/$name"
  if command -v zip >/dev/null; then
    (cd "$parent" && zip -q -r -9 "$name" mingw64)
  else
    (cd "$parent" && python3 -m zipfile -c "$name" mingw64)
  fi
  log "packaged $parent/$name ($(du -h "$parent/$name" | cut -f1))"
}
