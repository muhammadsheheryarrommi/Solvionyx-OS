#!/usr/bin/env bash
# Remove partial/failed ISO build output and unmount chroot bind mounts safely.
set -eu

BUILD_DIR="${SOLVIONYX_BUILD_DIR:-$HOME/solvionyx-build/solvionyx_build}"
CHROOT="$BUILD_DIR/chroot"

log() { echo "[clean_build] $*"; }

log "Target: $BUILD_DIR"

if [ -d "$CHROOT/dev" ]; then
  sudo umount -lf "$CHROOT/sys"      2>/dev/null || true
  sudo umount -lf "$CHROOT/proc"      2>/dev/null || true
  sudo umount -lf "$CHROOT/dev/pts"   2>/dev/null || true
  sudo umount -lf "$CHROOT/dev"       2>/dev/null || true
  log "Chroot binds unmounted (if mounted)"
fi

sudo rm -rf "$BUILD_DIR" || true

# Optional stale temp on host
sudo rm -rf "${TMPDIR:-/tmp}/solvionyx-build"* 2>/dev/null || true

log "Done — next build starts from scratch"
