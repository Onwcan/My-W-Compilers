#!/usr/bin/env bash
# Builds the Windows toolchain on Linux (a "Canadian cross"). This is the build that
# makes our releases. Linux is only the build machine: every program it produces is a
# native x64 Windows program.
#
#   Stage 1: a Linux -> Windows cross compiler, used only during the build.
#   Stage 2: the Windows toolchain itself (binutils, mingw-w64 and its tools, GCC,
#            gdb and gdbserver, make), compiled by the stage 1 compiler.
#
# Needs on the build machine: gcc, g++, make, m4, autoconf, bison, flex, texinfo, curl,
# tar, xz, bzip2, zip (or python3), and the GMP / MPFR / MPC development packages
# (they're used only by the stage 1 compiler).
#
# Example:
#   bash toolchain/build-cross.sh --sources ~/src --work ~/build --out ~/out

source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
parse_args "$@"

BUILD=$(gcc -dumpmachine)
CROSS=$WORK/cross    # stage 1 compiler
DEPS=$WORK/host-deps # GMP, MPFR, MPC and ISL, built for Windows
TC=$OUT$PREFIX       # the toolchain being installed (moved to OUT/mingw64 at the end)
BUILD_PYTHON=$WORK/build-python/python # Python for Linux, used only during the build
export PATH="$CROSS/bin:$PATH"
use_static_specs "$WORK"
use_path_maps "$WORK"

# ---------------------------------------------------------------------------
# Stage 1: Linux -> Windows cross compiler
# ---------------------------------------------------------------------------

s1_binutils() {
  fresh_build_dir s1-binutils
  "$(src binutils)/configure" --prefix="$CROSS" --with-sysroot="$CROSS" "${BINUTILS_OPTS[@]}"
  make -j"$JOBS"
  make install
  drop_build_dir s1-binutils
}

s1_headers() {
  fresh_build_dir s1-headers
  "$(src mingw-w64)/mingw-w64-headers/configure" --host="$TARGET" \
    --prefix="$CROSS/$TARGET" "${HEADERS_OPTS[@]}"
  make install
  # GCC looks for the Windows headers in <sysroot>PREFIX/TARGET/include (see
  # patches/gcc/0001).
  mkdir -p "$CROSS$PREFIX"
  ln -sfn "$CROSS/$TARGET" "$CROSS$PREFIX/$TARGET"
  drop_build_dir s1-headers
}

s1_gcc_compiler() {
  fresh_build_dir s1-gcc
  "$(src gcc)/configure" --prefix="$CROSS" --with-sysroot="$CROSS" \
    --target="$TARGET" \
    --enable-languages=c,c++ \
    --enable-threads=posix \
    --disable-multilib \
    --disable-nls \
    --disable-werror \
    --enable-checking=release \
    --disable-libgomp \
    --disable-libstdcxx-pch
  make -j"$JOBS" all-gcc
  make install-gcc
}

s1_crt() {
  fresh_build_dir s1-crt
  # The CRT finds the headers in <prefix>/include by default.
  "$(src mingw-w64)/mingw-w64-crt/configure" --host="$TARGET" \
    --prefix="$CROSS/$TARGET" "${CRT_OPTS[@]}" CFLAGS="$TARGET_CFLAGS"
  make -j"$JOBS"
  make install
  drop_build_dir s1-crt
}

s1_winpthreads() {
  fresh_build_dir s1-winpthreads
  "$(src mingw-w64)/mingw-w64-libraries/winpthreads/configure" --host="$TARGET" \
    --prefix="$CROSS/$TARGET" "${WINPTHREADS_OPTS[@]}" CFLAGS="$TARGET_CFLAGS"
  make -j"$JOBS"
  make install
  drop_build_dir s1-winpthreads
}

s1_gcc_libraries() {
  cd "$WORK/build/s1-gcc"
  make -j"$JOBS"
  make install
  drop_build_dir s1-gcc
}

# Cross-building Python takes a Python of the same version that runs on the build
# machine. It comes from the original source: the patches are for Windows only.
s1_python() {
  rm -rf "$WORK/build-python"
  mkdir -p "$WORK/build-python"
  cd "$WORK/build-python"
  src_entry python
  tar -xf "$SOURCES/$SRC_FILE" --strip-components=1
  ./configure "${PYTHON_OPTS[@]}" CFLAGS=-O2
  make -j"$JOBS" python
}

# ---------------------------------------------------------------------------
# Stage 2: the Windows toolchain
# ---------------------------------------------------------------------------

s2_gmp() {
  fresh_build_dir s2-gmp
  # GMP 6.3.0's configure tests use pre-C23 declarations (see OLD_C_STD).
  "$(src gmp)/configure" --build="$BUILD" --host="$TARGET" --prefix="$DEPS" \
    --enable-static --disable-shared \
    CC="$TARGET-gcc $OLD_C_STD $PATH_MAPS" CC_FOR_BUILD="gcc $OLD_C_STD"
  make -j"$JOBS"
  make install
  drop_build_dir s2-gmp
}

s2_mpfr() {
  fresh_build_dir s2-mpfr
  "$(src mpfr)/configure" --build="$BUILD" --host="$TARGET" --prefix="$DEPS" \
    --enable-static --disable-shared --with-gmp="$DEPS" CC="$TARGET-gcc $PATH_MAPS"
  make -j"$JOBS"
  make install
  drop_build_dir s2-mpfr
}

s2_mpc() {
  fresh_build_dir s2-mpc
  "$(src mpc)/configure" --build="$BUILD" --host="$TARGET" --prefix="$DEPS" \
    --enable-static --disable-shared --with-gmp="$DEPS" --with-mpfr="$DEPS" \
    CC="$TARGET-gcc $PATH_MAPS"
  make -j"$JOBS"
  make install
  drop_build_dir s2-mpc
}

s2_isl() {
  fresh_build_dir s2-isl
  "$(src isl)/configure" --build="$BUILD" --host="$TARGET" --prefix="$DEPS" \
    --enable-static --disable-shared --with-gmp-prefix="$DEPS" CC="$TARGET-gcc $PATH_MAPS"
  make -j"$JOBS"
  make install
  drop_build_dir s2-isl
}

s2_libiconv() {
  fresh_build_dir s2-libiconv
  "$(src libiconv)/configure" --build="$BUILD" --host="$TARGET" --prefix="$DEPS" \
    "${LIBICONV_OPTS[@]}" CC="$TARGET-gcc $PATH_MAPS"
  make -j"$JOBS"
  make install
  drop_build_dir s2-libiconv
}

s2_manifest() {
  make_manifest_dir "$TARGET-windres"
}

s2_binutils() {
  fresh_build_dir s2-binutils
  "$(src binutils)/configure" --build="$BUILD" --host="$TARGET" --prefix="$PREFIX" \
    "${BINUTILS_OPTS[@]}" "${SHIPPED_LD_OPTS[@]}" \
    CFLAGS="$HOST_CFLAGS" CXXFLAGS="$HOST_CFLAGS" LDFLAGS="$(manifest_ldflags)"
  make -j"$JOBS"
  make install DESTDIR="$OUT"
  drop_build_dir s2-binutils
}

s2_headers() {
  fresh_build_dir s2-headers
  "$(src mingw-w64)/mingw-w64-headers/configure" --build="$BUILD" --host="$TARGET" \
    --prefix="$PREFIX/$TARGET" "${HEADERS_OPTS[@]}"
  make install DESTDIR="$OUT"
  drop_build_dir s2-headers
}

s2_crt() {
  fresh_build_dir s2-crt
  # --with-sysroot: where the CRT finds the headers (DIR/include); the prefix
  # only exists under DESTDIR.
  "$(src mingw-w64)/mingw-w64-crt/configure" --build="$BUILD" --host="$TARGET" \
    --prefix="$PREFIX/$TARGET" --with-sysroot="$TC/$TARGET" "${CRT_OPTS[@]}" \
    CFLAGS="$TARGET_CFLAGS"
  make -j"$JOBS"
  make install DESTDIR="$OUT"
  drop_build_dir s2-crt
}

s2_winpthreads() {
  fresh_build_dir s2-winpthreads
  "$(src mingw-w64)/mingw-w64-libraries/winpthreads/configure" --build="$BUILD" \
    --host="$TARGET" --prefix="$PREFIX/$TARGET" "${WINPTHREADS_OPTS[@]}" \
    CFLAGS="$TARGET_CFLAGS"
  make -j"$JOBS"
  make install DESTDIR="$OUT"
  drop_build_dir s2-winpthreads
}

s2_gcc() {
  fresh_build_dir s2-gcc
  # Build sysroot: DIR/opt/mywc/x86_64-w64-mingw32 has the headers and the runtime.
  "$(src gcc)/configure" --build="$BUILD" --host="$TARGET" --prefix="$PREFIX" \
    --with-build-sysroot="$OUT" \
    --with-gmp="$DEPS" --with-mpfr="$DEPS" --with-mpc="$DEPS" --with-isl="$DEPS" \
    --with-libiconv-prefix="$DEPS" "${GCC_OPTS[@]}" \
    CFLAGS="$HOST_CFLAGS" CXXFLAGS="$HOST_CFLAGS" LDFLAGS="$(manifest_ldflags)" \
    CFLAGS_FOR_TARGET="$TARGET_CFLAGS" CXXFLAGS_FOR_TARGET="$TARGET_CFLAGS"
  hide_build_options
  # GCC adds -nostdinc++ for libstdc++ only when it builds with its own new compiler. Without
  # it, the cross compiler's C++ headers get mixed with the new ones, and the module std fails.
  # A variable for make isn't enough: GCC's Makefile doesn't pass those on (MAKEOVERRIDES).
  sed -i "s/^RAW_CXX_FOR_TARGET=.*$TARGET-c++\$/& -nostdinc++/" Makefile
  grep -q '^RAW_CXX_FOR_TARGET=.* -nostdinc++$' Makefile ||
    die "GCC's Makefile has changed: can't add -nostdinc++ for libstdc++"
  make -j"$JOBS"
  make install DESTDIR="$OUT"
  check_std_module "$TC"
  drop_build_dir s2-gcc
}

s2_python() {
  fresh_build_dir s2-python
  "$(srcdir_of python)/configure" --build="$BUILD" --host="$TARGET" --prefix="$PREFIX" \
    --with-build-python="$BUILD_PYTHON" "${PYTHON_OPTS[@]}" \
    CFLAGS="$HOST_CFLAGS" LDFLAGS="$HOST_LDFLAGS"
  make -j"$JOBS" "libpython$(python_series).a"
  install_python_library "$GDB_PYTHON"
  install_python_stdlib "$TC"
  drop_build_dir s2-python
}

s2_gdb() {
  fresh_build_dir s2-gdb
  "$(src gdb)/configure" --build="$BUILD" --host="$TARGET" --prefix="$PREFIX" \
    "${GDB_OPTS[@]}" --with-python="$GDB_PYTHON_CONFIG" \
    --with-gmp="$DEPS" --with-mpfr="$DEPS" \
    --with-libgmp-prefix="$DEPS" --with-libmpfr-prefix="$DEPS" \
    --with-libiconv-prefix="$DEPS" --with-libexpat-prefix="$GDB_PYTHON/expat" \
    CFLAGS="$HOST_CFLAGS" CXXFLAGS="$HOST_CFLAGS" LDFLAGS="$(manifest_ldflags)"
  make -j"$JOBS" all-gdb all-gdbserver
  make install-gdb install-gdbserver DESTDIR="$OUT"
  drop_build_dir s2-gdb
}

s2_make() {
  fresh_build_dir s2-make
  "$(src make)/configure" --build="$BUILD" --host="$TARGET" --prefix="$PREFIX" \
    "${MAKE_OPTS[@]}" \
    CFLAGS="$HOST_CFLAGS $OLD_C_STD" LDFLAGS="$(manifest_ldflags)"
  make -j"$JOBS"
  make install DESTDIR="$OUT"
  drop_build_dir s2-make
}

s2_tools() {
  local t
  for t in "${MINGW_TOOLS[@]}"; do
    fresh_build_dir "s2-$t"
    # No --target: it would make widl install as x86_64-w64-mingw32-widl.exe.
    "$(src mingw-w64)/mingw-w64-tools/$t/configure" --build="$BUILD" --host="$TARGET" \
      --prefix="$PREFIX" CFLAGS="$HOST_CFLAGS" LDFLAGS="$(manifest_ldflags)"
    # LDFLAGS again: gendef's configure empties it when built without libmangle.
    make -j"$JOBS" LDFLAGS="$(manifest_ldflags)"
    make install DESTDIR="$OUT"
    drop_build_dir "s2-$t"
  done
}

finish() {
  # Dynamically linked user programs need the runtime DLLs next to gcc.exe.
  collect_runtime_dlls "$TC"
  install_default_manifest "$CROSS/bin/$TARGET-windres" "$TC/$TARGET/lib"
  finish_layout
  local root=$OUT/mingw64
  remove_unix_files "$root"
  strip_binaries "$CROSS/bin/$TARGET-strip" "$root"
  strip_static_libs "$CROSS/bin/$TARGET-strip" "$root"
  install_gdbinit "$root"
  compile_python_files "$root" "$BUILD_PYTHON" -u PYTHONHOME -u PYTHONPATH
  install_licenses "$root"
  write_info "$root" "cross (Linux -> Windows, Canadian cross)" \
    "$(gcc --version | head -n 1); stage 1: GCC $(src_entry gcc && echo "$SRC_VERSION") cross"
  report_manifests "$root" | tee "$OUT/manifest-report.txt"
}

# ---------------------------------------------------------------------------

log "toolchain build (cross): build=$BUILD target=$TARGET jobs=$JOBS"
fetch_all
extract_all

step s1-binutils s1_binutils
step s1-headers s1_headers
step s1-gcc-compiler s1_gcc_compiler
step s1-crt s1_crt
step s1-winpthreads s1_winpthreads
step s1-gcc-libraries s1_gcc_libraries
step s1-python s1_python

step s2-gmp s2_gmp
step s2-mpfr s2_mpfr
step s2-mpc s2_mpc
step s2-isl s2_isl
step s2-libiconv s2_libiconv
step s2-manifest s2_manifest
step s2-binutils s2_binutils
step s2-headers s2_headers
step s2-crt s2_crt
step s2-winpthreads s2_winpthreads
step s2-gcc s2_gcc
step s2-python s2_python
step s2-gdb s2_gdb
step s2-make s2_make
step s2-tools s2_tools
step finish finish

package_zip "$OUT" mywc-toolchain-cross.zip
log "all done; step times:"
cat "$WORK/timings.txt"
