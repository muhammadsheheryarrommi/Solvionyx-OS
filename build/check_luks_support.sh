#!/bin/bash
# Fail the build if the installer offers full-disk encryption but the image
# cannot boot an encrypted system.
#
# These two facts live in different files and neither one knows about the
# other: partition.conf decides whether the "Encrypt system" checkbox appears,
# and the package list decides whether cryptsetup-initramfs is present to
# unlock the disk at boot. Enable the first without the second and the
# installer completes successfully, reboots, and stops at an initramfs prompt
# that cannot ask for a passphrase -- with the user's data already encrypted
# behind a key nothing can now use.
#
# That failure cannot be caught later. It is not visible in the chroot, not
# visible in the ISO, and not visible until someone has installed over their
# disk. Hence a build gate.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PART="$ROOT/partition.conf"
LISTS="$ROOT/build/config/package-lists"

fail=0

luks="$(grep -E '^[[:space:]]*enableLuksAutomatedPartitioning[[:space:]]*:' "$PART" 2>/dev/null \
        | tail -1 | awk -F: '{print $2}' | tr -d ' ')"

if [ "$luks" = "true" ]; then
    echo "  installer offers encrypted installs (enableLuksAutomatedPartitioning: true)"
    for pkg in cryptsetup cryptsetup-initramfs; do
        # Match a whole line, not a substring: "cryptsetup" appears inside
        # "cryptsetup-initramfs", so a loose grep would report the second as
        # satisfying a check for the first.
        if grep -qxE "[[:space:]]*${pkg}[[:space:]]*" "$LISTS"/*.list 2>/dev/null; then
            echo "  ok    $pkg is in the package list"
        else
            echo "  FAIL  $pkg is MISSING -- an encrypted install would not boot" >&2
            fail=1
        fi
    done
else
    echo "  installer does not offer encrypted installs; nothing to check"
fi

exit $fail
