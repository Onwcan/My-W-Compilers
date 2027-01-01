#!/usr/bin/env bash
# Builds the Windows toolchain natively on Windows, in an MSYS2 UCRT64 shell.
#
# This is the second build: it checks build-cross.sh, which makes our releases, and it
# is the way to build the toolchain from source on Windows. MSYS2 is needed only for
# the build; the finished toolchain doesn't use it.
#
# MSYS2's own GCC (package mingw-w64-ucrt-x86_64-gcc) is the bootstrap compiler. It
# builds binutils, mingw-w64 and GCC. The new GCC then builds Python, gdb and gdbserver,
# make and mingw-w64's tools. Sources and options are the same as in build-cross.sh, so
# the two results can be compared.
#
# Needs (MSYS2 packages): base-devel, autotools, mingw-w64-ucrt-x86_64-gcc, m4, bison,
# flex, texinfo, zip, curl.
#
# Example (in the MSYS2 UCRT64 shell):
#   bash toolchain/build-native.sh --sources /d/src --work /d/build --out /d/out

source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
parse_args "$@"

[[ ${MSYSTEM:-} == UCRT64 ]] || die "run this in an MSYS2 UCRT64 shell (MSYSTEM=UCRT64)"

# config.guess would report the MSYS environment, not Windows, so every
# component gets build and host spelled out.
HOSTOPTS=(--build="$TARGET" --host="$TARGET")
DEPS=$WORK/host-deps    # GMP, MPFR, MPC, ISL and libiconv for GCC
GDB_DEPS=$WORK/gdb-deps # GMP, MPFR and libiconv for gdb, built with the new GCC
TC=$OUT$PREFIX          # the toolchain being installed (moved to OUT/mingw64 at the end)
BUILD_PYTHON=$WORK/build-python/python.exe # used only during the build

# Native Windows programs get Windows-style paths (D:/a/...).
winpath() { cygpath -m "$1"; }

# Every configure runs through srcdir_of, a path relative to its build folder
# (../../src/<package>), as MSYS2's own packages do. Configure scripts put their
# source path into test programs (GMP: #include "$srcdir/gmp-h.in"), and native
# gcc.exe can't open an MSYS path such as /d/a/... there.

use_static_specs "$(winpath "$WORK")"
use_path_maps "$(winpath "$WORK")"
HOST_MANIFEST_LDFLAGS=$(manifest_ldflags "$(winpath "$WORK")")

# MSYS2 rewrites Unix paths in the arguments of native programs. For -D options that
# would put its own folder into our programs: -DPREFIX="/opt/mywc" would become
# "D:/.../msys64/opt/mywc". So arguments that start with -D stay as they are.
export MSYS2_ARG_CONV_EXCL='-D'

# MSYS2's GCC brings its own zstd and libiconv, and configure would link them into
# our exes. build-cross.sh has no zstd, and its libiconv is our own (sources.txt), which
# only GCC and gdb get: they turn this answer to "checking for iconv" off again.
export am_cv_func_iconv=no
NO_MSYS2_LIBS=(--without-zstd)

# with_new_gcc FUNCTION [ARGS...]: runs a build step with our new GCC instead of
# MSYS2's, so the result uses our C runtime and winpthreads (pinned releases) and our
# GCC's thread-local storage, as in build-cross.sh. MSYS2's are newer snapshots with
# other settings; a gdb built with them printed its version and then failed on exit.
with_new_gcc() {
  export PATH="$TC/bin:$PATH"
  "$@"
}

# s_gmp DIR, s_mpfr DIR, s_libiconv DIR: build and install into DIR.
s_gmp() {
  local deps=$1
  fresh_build_dir gmp
  # GMP 6.3.0's configure tests use pre-C23 declarations (see OLD_C_STD).
  "$(srcdir_of gmp)/configure" "${HOSTOPTS[@]}" --prefix="$deps" \
    --enable-static --disable-shared \
    CC="gcc $OLD_C_STD $PATH_MAPS" CC_FOR_BUILD="gcc $OLD_C_STD"
  make -j"$JOBS"
  make install
  drop_build_dir gmp
}

s_mpfr() {
  local deps=$1
  fresh_build_dir mpfr
  "$(srcdir_of mpfr)/configure" "${HOSTOPTS[@]}" --prefix="$deps" \
    --enable-static --disable-shared --with-gmp="$(winpath "$deps")" CC="gcc $PATH_MAPS"
  make -j"$JOBS"
  make install
  drop_build_dir mpfr
}

s_mpc() {
  fresh_build_dir mpc
  "$(srcdir_of mpc)/configure" "${HOSTOPTS[@]}" --prefix="$DEPS" \
    --enable-static --disable-shared \
    --with-gmp="$(winpath "$DEPS")" --with-mpfr="$(winpath "$DEPS")" CC="gcc $PATH_MAPS"
  make -j"$JOBS"
  make install
  drop_build_dir mpc
}

s_isl() {
  fresh_build_dir isl
  "$(srcdir_of isl)/configure" "${HOSTOPTS[@]}" --prefix="$DEPS" \
    --enable-static --disable-shared --with-gmp-prefix="$(winpath "$DEPS")" \
    CC="gcc $PATH_MAPS"
  make -j"$JOBS"
  make install
  drop_build_dir isl
}

s_libiconv() {
  local deps=$1
  fresh_build_dir libiconv
  "$(srcdir_of libiconv)/configure" "${HOSTOPTS[@]}" --prefix="$deps" \
    "${LIBICONV_OPTS[@]}" CC="gcc $PATH_MAPS"
  make -j"$JOBS"
  make install
  drop_build_dir libiconv
}

s_manifest() {
  make_manifest_dir windres
}

s_binutils() {
  fresh_build_dir binutils
  "$(srcdir_of binutils)/configure" "${HOSTOPTS[@]}" --prefix="$PREFIX" \
    "${BINUTILS_OPTS[@]}" "${SHIPPED_LD_OPTS[@]}" "${NO_MSYS2_LIBS[@]}" \
    CFLAGS="$HOST_CFLAGS" CXXFLAGS="$HOST_CFLAGS" LDFLAGS="$HOST_MANIFEST_LDFLAGS"
  make -j"$JOBS"
  make install DESTDIR="$OUT"
  drop_build_dir binutils
}

s_headers() {
  fresh_build_dir headers
  "$(srcdir_of mingw-w64)/mingw-w64-headers/configure" "${HOSTOPTS[@]}" \
    --prefix="$PREFIX/$TARGET" "${HEADERS_OPTS[@]}"
  make install DESTDIR="$OUT"
  drop_build_dir headers
}

s_crt() {
  fresh_build_dir crt
  # --with-sysroot: where the CRT finds the headers (DIR/include); the prefix
  # only exists under DESTDIR.
  "$(srcdir_of mingw-w64)/mingw-w64-crt/configure" "${HOSTOPTS[@]}" \
    --prefix="$PREFIX/$TARGET" --with-sysroot="$(winpath "$TC/$TARGET")" "${CRT_OPTS[@]}" \
    CFLAGS="$TARGET_CFLAGS"
  make -j"$JOBS"
  make install DESTDIR="$OUT"
  drop_build_dir crt
}

s_winpthreads() {
  fresh_build_dir winpthreads
  "$(srcdir_of mingw-w64)/mingw-w64-libraries/winpthreads/configure" "${HOSTOPTS[@]}" \
    --prefix="$PREFIX/$TARGET" "${WINPTHREADS_OPTS[@]}" CFLAGS="$TARGET_CFLAGS"
  make -j"$JOBS"
  make install DESTDIR="$OUT"
  drop_build_dir winpthreads
}

s_gcc() {
  fresh_build_dir gcc
  # Our new binutils, not MSYS2's, assemble and link the GCC libraries.
  export PATH="$TC/bin:$PATH"
  unset am_cv_func_iconv
  # Build sysroot: DIR/opt/mywc/x86_64-w64-mingw32 has the headers and the runtime.
  "$(srcdir_of gcc)/configure" "${HOSTOPTS[@]}" --prefix="$PREFIX" \
    --disable-bootstrap \
    --with-build-sysroot="$(winpath "$OUT")" \
    --with-gmp="$(winpath "$DEPS")" --with-mpfr="$(winpath "$DEPS")" \
    --with-mpc="$(winpath "$DEPS")" --with-isl="$(winpath "$DEPS")" \
    --with-libiconv-prefix="$(winpath "$DEPS")" \
    "${GCC_OPTS[@]}" "${NO_MSYS2_LIBS[@]}" \
    CFLAGS="$HOST_CFLAGS" CXXFLAGS="$HOST_CFLAGS" LDFLAGS="$HOST_MANIFEST_LDFLAGS" \
    CFLAGS_FOR_TARGET="$TARGET_CFLAGS" CXXFLAGS_FOR_TARGET="$TARGET_CFLAGS"
  hide_build_options
  make -j"$JOBS" all-gcc
  # The rest are the libraries for users' programs. They must not look for libiconv.
  export am_cv_func_iconv=no
  make -j"$JOBS"
  make install DESTDIR="$OUT"
  check_std_module "$TC"
  drop_build_dir gcc
}

s_python() {
  local series
  series=$(python_series)
  fresh_build_dir python
  "$(srcdir_of python)/configure" "${HOSTOPTS[@]}" --prefix="$PREFIX" \
    "${PYTHON_OPTS[@]}" CFLAGS="$HOST_CFLAGS" LDFLAGS="$HOST_LDFLAGS"
  # python.exe is not shipped: it precompiles the Python files in the last step.
  make -j"$JOBS" "libpython$series.a" python.exe
  mkdir -p "${BUILD_PYTHON%/*}"
  cp python.exe "$BUILD_PYTHON"
  install_python_library "$(winpath "$GDB_PYTHON")"
  install_python_stdlib "$TC"
  drop_build_dir python
}

s_gdb() {
  fresh_build_dir gdb
  unset am_cv_func_iconv
  "$(srcdir_of gdb)/configure" "${HOSTOPTS[@]}" --prefix="$PREFIX" \
    "${GDB_OPTS[@]}" "${NO_MSYS2_LIBS[@]}" --with-python="$GDB_PYTHON_CONFIG" \
    --with-gmp="$(winpath "$GDB_DEPS")" --with-mpfr="$(winpath "$GDB_DEPS")" \
    --with-libgmp-prefix="$(winpath "$GDB_DEPS")" \
    --with-libmpfr-prefix="$(winpath "$GDB_DEPS")" \
    --with-libiconv-prefix="$(winpath "$GDB_DEPS")" \
    --with-libexpat-prefix="$(winpath "$GDB_PYTHON/expat")" \
    CFLAGS="$HOST_CFLAGS" CXXFLAGS="$HOST_CFLAGS" LDFLAGS="$HOST_MANIFEST_LDFLAGS"
  make -j"$JOBS" all-gdb all-gdbserver
  make install-gdb install-gdbserver DESTDIR="$OUT"
  drop_build_dir gdb
}

s_make() {
  fresh_build_dir make
  "$(srcdir_of make)/configure" "${HOSTOPTS[@]}" --prefix="$PREFIX" \
    "${MAKE_OPTS[@]}" \
    CFLAGS="$HOST_CFLAGS $OLD_C_STD" LDFLAGS="$HOST_MANIFEST_LDFLAGS"
  make -j"$JOBS"
  make install DESTDIR="$OUT"
  drop_build_dir make
}

s_tools() {
  local t
  for t in "${MINGW_TOOLS[@]}"; do
    fresh_build_dir "$t"
    "$(srcdir_of mingw-w64)/mingw-w64-tools/$t/configure" "${HOSTOPTS[@]}" \
      --prefix="$PREFIX" CFLAGS="$HOST_CFLAGS" LDFLAGS="$HOST_MANIFEST_LDFLAGS"
    # LDFLAGS again: gendef's configure empties it when built without libmangle.
    make -j"$JOBS" LDFLAGS="$HOST_MANIFEST_LDFLAGS"
    make install DESTDIR="$OUT"
    drop_build_dir "$t"
  done
}

finish() {
  # Dynamically linked user programs need the runtime DLLs next to gcc.exe.
  collect_runtime_dlls "$TC"
  install_default_manifest windres "$TC/$TARGET/lib"
  finish_layout
  local root=$OUT/mingw64
  remove_unix_files "$root"
  strip_binaries strip "$root"
  strip_static_libs strip "$root"
  install_gdbinit "$root"
  compile_python_files "$root" "$BUILD_PYTHON" -u PYTHONPATH PYTHONHOME="$(winpath "$root")"
  install_licenses "$root"
  write_info "$root" "native (MSYS2 UCRT64 on Windows)" "$(gcc --version | head -n 1)"
  report_manifests "$root" | tee "$OUT/manifest-report.txt"
}

# ---------------------------------------------------------------------------

log "toolchain build (native): target=$TARGET jobs=$JOBS"
fetch_all
extract_all

step gmp s_gmp "$DEPS"
step mpfr s_mpfr "$DEPS"
step mpc s_mpc
step isl s_isl
step libiconv s_libiconv "$DEPS"
step manifest s_manifest
step binutils s_binutils
step headers s_headers
step crt s_crt
step winpthreads s_winpthreads
step gcc s_gcc
step gdb-gmp with_new_gcc s_gmp "$GDB_DEPS"
step gdb-mpfr with_new_gcc s_mpfr "$GDB_DEPS"
step gdb-libiconv with_new_gcc s_libiconv "$GDB_DEPS"
step python with_new_gcc s_python
step gdb with_new_gcc s_gdb
step make with_new_gcc s_make
step tools with_new_gcc s_tools
step finish finish

package_zip "$OUT" mywc-toolchain-native.zip
log "all done; step times:"
cat "$WORK/timings.txt"
