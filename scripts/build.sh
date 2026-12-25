#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
set -euo pipefail
unset CDPATH
export LC_ALL=C
cd -P "$(dirname "$0")/.."
source scripts/compiler.sh
"${cc[@]}" tests/host.cpp "$stage/film.o" "${link[@]}" -o "$stage/test-host"
"$stage/test-host"
for name in film.o test-host; do
    [[ ! -L build/$name && ! -d build/$name ]] || stop "Invalid build/$name"
    mv -f "$stage/$name" build/
done
