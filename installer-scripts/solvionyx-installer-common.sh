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
        if solvionyx_is_real_disk "$cand"; then
            printf '%s\n' "$cand"; return 0
        fi
    done

    # Fallback: ask the kernel for a Calamares target mount.
    cand=$(findmnt -rno TARGET 2>/dev/null | grep -m1 -E '^/tmp/calamares-root')
    if [ -n "$cand" ] && solvionyx_is_real_disk "$cand"; then
        printf '%s\n' "$cand"; return 0
    fi

    # Last resort: the first real on-disk filesystem mounted anywhere but /.
    cand=$(findmnt -rno TARGET,SOURCE,FSTYPE 2>/dev/null \
           | awk '$2 ~ /^\/dev\// && $3 ~ /^(ext[234]|btrfs|xfs|f2fs)$/ && $1 != "/" {print $1; exit}')
    if [ -n "$cand" ]; then printf '%s\n' "$cand"; return 0; fi

    return 1
}

# True when writes under $1 land on a real block device with a real on-disk
# filesystem -- i.e. not the live overlay, tmpfs or the squashfs.
#
# Uses findmnt when available, otherwise parses /proc/self/mountinfo directly.
# Depending on a single external tool is what broke the previous version: the
# check failed and a perfectly good target was discarded.
solvionyx_is_real_disk() {
    local p="$1" src fstype

    if command -v findmnt >/dev/null 2>&1; then
        src=$(findmnt -no SOURCE --target "$p" 2>/dev/null)
        fstype=$(findmnt -no FSTYPE --target "$p" 2>/dev/null)
    else
        # Longest mount point that is a prefix of $p wins -- that is the
        # filesystem $p actually lives on.
        local best="" line mp fs sc
        while read -r line; do
            mp=$(printf '%s' "$line" | awk '{print $5}')
            fs=$(printf '%s' "$line" | awk '{for(i=7;i<=NF;i++) if($i=="-"){print $(i+1); exit}}')
            sc=$(printf '%s' "$line" | awk '{for(i=7;i<=NF;i++) if($i=="-"){print $(i+2); exit}}')
            case "$p/" in
                "$mp"/*|"$mp") if [ ${#mp} -ge ${#best} ]; then best="$mp"; fstype="$fs"; src="$sc"; fi ;;
            esac
        done < /proc/self/mountinfo
    fi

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
