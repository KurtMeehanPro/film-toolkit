#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Modified 2026-12-24. See PROVENANCE.md.
# Source from the project root. Build artifacts always stay in the calling project.
stop() { echo "$*" >&2; exit 2; }
[[ $(uname -sm) == 'Darwin arm64' ]] || stop 'Requires Apple silicon macOS.'
: "${LLVM_BIN:?Point LLVM_BIN at the upstream LLVM 23.1.4 bin directory}"
LLVM_BIN=$(cd -P "$LLVM_BIN" && pwd)
export PATH="$LLVM_BIN:$PATH" SDKROOT="${SDKROOT:-/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk}"
[[ -d $SDKROOT && -x $LLVM_BIN/clang++ && -x $LLVM_BIN/ld64.lld ]] || stop 'Missing SDK or LLVM tools.'
version=$("$LLVM_BIN/clang++" --version)
[[ $version == 'clang version 23.1.4 '* ]] || stop 'Expected upstream clang++ 23.1.4.'
echo "${version%%$'\n'*}"
[[ ! -L build ]] || stop 'Refusing linked build directory.'
mkdir -p build
for dir in data data/tmp; do
    [[ ! -L $dir ]] || stop "Linked $dir"
    [[ -d $dir ]] || mkdir "$dir"
done
export TMPDIR="$PWD/data/tmp"
stage=$(mktemp -d "$TMPDIR/compile.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
tool=$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cc=("$LLVM_BIN/clang++" -std=c++17 -O3 -Wall -Wextra -fno-modules -fno-lto -isysroot "$SDKROOT" -I"$tool/include")
link=(-fuse-ld=lld -framework Metal -framework Foundation -framework CoreGraphics -framework ImageIO -lobjc)
"${cc[@]}" -fobjc-arc -fblocks -c "$tool/src/film.mm" -o "$stage/film.o"
