#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Modified 2026-12-24. See PROVENANCE.md.
# Sourced by film.sh. Receipt checks always run from inside the take.
regular() {
    local item
    for item in "$@"; do
        [[ ! -L $item && -f $item && -s $item ]] || stop "Missing, linked or empty $item"
    done
}
free() {
    local item
    for item in "$@"; do
        [[ ! -L $item && ! -e $item ]] || stop "Occupied $item"
    done
}
receipt() {
    local action=$1 name=$2 hashes
    shift 2
    regular "$@"
    case "$action" in
        record)
            free "$name"
            hashes=$(shasum -a 256 "$@")
            printf '%s\n' "$hashes" >"$name" ;;
        check)
            regular "$name"
            # Compare the exact allowlist. Never open paths supplied by the receipt.
            shasum -a 256 "$@" | cmp - "$name" || stop "Mismatch in $name" ;;
        *) stop 'Unknown receipt action' ;;
    esac
}
render_receipt() {
    receipt "$1" render.sha256 "${raw[@]}"
}
encoded_receipt() {
    receipt "$1" encoded.sha256 "${encoded[@]}"
}
accepted_receipt() {
    [[ -d checks && ! -L checks ]] || stop 'Missing or linked checks'
    receipt "$1" checks/verified.sha256 "${encoded[@]}" "${stills[@]}" encoded.sha256 \
        settings.txt products.sha256 render.log render.summary render.time checks/{packets,decode,timeline}.log
}
