#!/bin/bash
# Shared helper for the Solvionyx Calamares shellprocess steps.
#
# Calamares' shellprocess `command:` is a single shell string and its variable
# expansion differs across versions (${ROOT} in current docs, @@ROOT@@ in
# older ones). Rather than depend on which one this build understands, resolve
# the target mount point defensively.
solvionyx_resolve_root() {
    local r="${1:-}"
    case "$r" in
        ''|'${ROOT}'|'@@ROOT@@'|'/') r="" ;;
    esac
    if [ -n "$r" ] && mountpoint -q "$r" 2>/dev/null; then
        printf '%s\n' "$r"; return 0
    fi
    # Calamares mounts the target under /tmp/calamares-root-*
    local c
    c=$(ls -d /tmp/calamares-root-* 2>/dev/null | head -1)
    if [ -n "$c" ] && mountpoint -q "$c" 2>/dev/null; then
        printf '%s\n' "$c"; return 0
    fi
    return 1
}
