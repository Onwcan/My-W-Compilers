#!/usr/bin/env bash
# Makes the source zip of a release: this repository as it was committed, with its build
# scripts and patches, and every source tarball that the toolchain is built from. The
# licenses of GCC and the other tools ask us to offer it next to the programs.
#
#   bash packaging/make-source-zip.sh --sources DIR --out DIR
#
# Tarballs that aren't in --sources yet are downloaded and checked, as in the toolchain
# build. Needs git, curl and zip.

source "$(dirname "${BASH_SOURCE[0]}")/../toolchain/lib/common.sh"

SOURCES='' OUT='' OFFLINE=0
while (($#)); do
  case $1 in
    --sources) SOURCES=${2:?--sources needs a folder}; shift 2 ;;
    --out) OUT=${2:?--out needs a folder}; shift 2 ;;
    --offline) OFFLINE=1; shift ;;
    *) die "unknown option: $1" ;;
  esac
done
[[ -n $SOURCES && -n $OUT ]] || die "--sources and --out are needed"
mkdir -p "$SOURCES" "$OUT"
OUT=$(cd "$OUT" && pwd)

repo=$(cd "$TOOLCHAIN_DIR/.." && pwd)
version=$(sed -n 's/^version = "\([^"]*\)".*/\1/p' "$repo/crates/mywc/Cargo.toml")
name=My_W_Compilers-$version-source
[[ ! -e $OUT/$name && ! -e $OUT/$name.zip ]] || die "$OUT/$name is there already"

fetch_all
mkdir -p "$OUT/$name/sources" "$OUT/$name/My-W-Compilers"
git -C "$repo" -c core.autocrlf=false archive HEAD | tar -x -C "$OUT/$name/My-W-Compilers"
for n in $(src_names); do
  src_entry "$n"
  cp "$SOURCES/$SRC_FILE" "$OUT/$name/sources/"
done

cat >"$OUT/$name/README.txt" <<END
Source code of My_W_Compilers $version
======================================

My-W-Compilers   our repository, commit $(git -C "$repo" rev-parse HEAD):
                 mywc, the build scripts, and our patches in toolchain/patches
sources          the unchanged source code of GCC and the other tools

To build the toolchain on Linux from these files alone (use absolute paths without spaces):

  bash My-W-Compilers/toolchain/build-cross.sh --offline \\
    --sources "\$PWD/sources" --work "\$PWD/work" --out "\$PWD/out"

My-W-Compilers/toolchain/README.md has the details, and the build on Windows.
My-W-Compilers/README.md explains how to build mywc and put everything together.
END

# The tarballs are compressed already.
(cd "$OUT" && zip -q -r -1 "$name.zip" "$name")
rm -rf "${OUT:?}/$name"
log "made $OUT/$name.zip ($(du -h "$OUT/$name.zip" | cut -f1))"
