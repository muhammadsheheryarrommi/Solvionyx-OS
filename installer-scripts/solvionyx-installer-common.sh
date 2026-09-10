#!/bin/bash
# Shared helper for the Solvionyx Calamares shellprocess steps.
#
# Resolving the target mount point:
#   * Calamares 3.2.x (this build reports 3.2.61) expands @@ROOT@@.
#   * Calamares 3.3+ documents ${ROOT}. An unexpanded "${ROOT}" reaches a shell
#     which expands the unset variable to "".
# Callers pass BOTH markers, so one of them is real.
#
# Do NOT gate on `mountpoint -q`. Calamares handed us a perfectly good path
# (/tmp/calamares-root-XXXXXX) and mountpoint returned false, so the candidate
# was thrown away and the install died. What actually matters is not "is this
# path the root of a mount" but "does writing here land on a real disk", so
# check that instead -- it is the property we care about and it is strictly
# safer.
solvionyx_resolve_root() {
    local cand
    for cand in "$@"; do
        case "$cand" in
            ''|'${ROOT}'|'@@ROOT@@'|'/') continue ;;
        esac
        [ -d "$cand" ] || continue
        if solvionyx_is_target_mount "$cand"; then
            printf '%s\n' "$cand"; return 0
        fi
    done

    # Fallback: ask the kernel for a Calamares target mount.
    cand=$(findmnt -rno TARGET 2>/dev/null | grep -m1 -E '^/tmp/calamares-root')
    if [ -n "$cand" ] && solvionyx_is_target_mount "$cand"; then
        printf '%s\n' "$cand"; return 0
    fi

    # NO further fallback, deliberately.
    #
    # There used to be a "first real on-disk filesystem mounted anywhere but /"
    # last resort. Testing with a bogus target showed it selecting the running
    # machine's /boot partition as the install target -- on a real machine it
    # could pick any mounted disk, including an existing OS. Refusing is the
    # only safe answer: mount-target creates the mount when Calamares fails to,
    # and everything else is a genuine error worth surfacing.

    return 1
}

# True when $1 is ITSELF a mount point, backed by a block device carrying a
# real on-disk filesystem.
#
# The distinction matters and getting it wrong is dangerous. An earlier version
# asked only "does this path live on some disk?", using `findmnt --target`,
# which walks UP to the enclosing filesystem. On any system where /tmp is on
# disk that is true of every path, so the installer decided an unmounted
# /tmp/calamares-root-XXXX was a valid target and was about to unpack the OS
# over the running system's root. Caught in simulation before shipping.
#
# So: exact mount-point match only. No --target.
solvionyx_is_target_mount() {
    local p="$1" src fstype

    if command -v findmnt >/dev/null 2>&1; then
        # No --target: this matches only if $p is itself a mount point.
        src=$(findmnt -no SOURCE "$p" 2>/dev/null | head -1)
        fstype=$(findmnt -no FSTYPE "$p" 2>/dev/null | head -1)
    else
        local line mp fs sc
        src=""; fstype=""
        while read -r line; do
            mp=$(printf '%s' "$line" | awk '{print $5}')
            [ "$mp" = "$p" ] || continue
            fs=$(printf '%s' "$line" | awk '{for(i=7;i<=NF;i++) if($i=="-"){print $(i+1); exit}}')
            sc=$(printf '%s' "$line" | awk '{for(i=7;i<=NF;i++) if($i=="-"){print $(i+2); exit}}')
            fstype="$fs"; src="$sc"
        done < /proc/self/mountinfo
    fi

    [ -n "$src" ] || return 1
    case "$fstype" in
        ext2|ext3|ext4|btrfs|xfs|f2fs) ;;
        *) return 1 ;;
    esac
    [ -b "$src" ] || return 1
    return 0
}

# Diagnostic used by every step's failure path.
solvionyx_dump_mounts() {
    echo "  --- candidate paths ---"
    local c
    for c in "$@"; do
        [ -n "$c" ] || continue
        printf '  %s: dir=%s source=%s fstype=%s\n' "$c" \
            "$([ -d "$c" ] && echo yes || echo no)" \
            "$(findmnt -no SOURCE --target "$c" 2>/dev/null || echo '-')" \
            "$(findmnt -no FSTYPE --target "$c" 2>/dev/null || echo '-')"
    done
    echo "  --- calamares / block-device mounts ---"
    if command -v findmnt >/dev/null 2>&1; then
        findmnt -rno TARGET,SOURCE,FSTYPE 2>/dev/null \
            | grep -E '^/tmp/calamares-root|/dev/' | head -20
    else
        awk '{mp=$5; for(i=7;i<=NF;i++) if($i=="-"){print mp, $(i+2), $(i+1); break}}' \
            /proc/self/mountinfo | grep -E '^/tmp/calamares-root|/dev/' | head -20
    fi
}
