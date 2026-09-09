#!/bin/bash
# Shared helper for the Solvionyx Calamares shellprocess steps.
#
# Resolving the target mount point is version-dependent and must not be guessed:
#   * Calamares 3.3+ documents ${ROOT} expansion.
#   * Calamares 3.2.x (this build reports 3.2.61) uses @@ROOT@@.
# A "${ROOT}" that Calamares does not expand is handed to a shell, which expands
# the unset variable to an EMPTY string -- that is exactly what happened:
#   [unpack] FATAL: could not resolve the target mount point (got '')
#
# So the callers pass BOTH markers and this picks the first usable one, then
# falls back to asking the kernel which filesystem Calamares actually mounted.
solvionyx_resolve_root() {
    local cand
    for cand in "$@"; do
        case "$cand" in
            ''|'${ROOT}'|'@@ROOT@@'|'/') continue ;;
        esac
        if mountpoint -q "$cand" 2>/dev/null; then
            printf '%s\n' "$cand"; return 0
        fi
    done

    # Fallback 1: Calamares mounts the target under a temp root. Ask findmnt
    # rather than globbing + mountpoint, which missed it before.
    cand=$(findmnt -rno TARGET 2>/dev/null | grep -m1 -E '^/tmp/calamares-root')
    if [ -n "$cand" ]; then printf '%s\n' "$cand"; return 0; fi

    # Fallback 2: the only writable on-disk filesystem mounted outside the live
    # overlay -- i.e. a real block device mounted somewhere under /tmp or /mnt.
    cand=$(findmnt -rno TARGET,SOURCE,FSTYPE 2>/dev/null \
           | awk '$2 ~ /^\/dev\// && $3 ~ /^(ext[234]|btrfs|xfs|f2fs)$/ && $1 != "/" {print $1; exit}')
    if [ -n "$cand" ]; then printf '%s\n' "$cand"; return 0; fi

    return 1
}
