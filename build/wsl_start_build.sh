#!/usr/bin/env bash
# Start GNOME ISO build from WSL (run as root: wsl -u root bash /path/to/wsl_start_build.sh)
set -eu
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"
LOG="$REPO_ROOT/build-output-wsl-$(date +%Y%m%d-%H%M%S).log"
echo "[wsl_start_build] Logging to $LOG"
bash "$REPO_ROOT/branding/scripts/sync-client-logos.sh" || true
exec bash "$REPO_ROOT/build/builder_v6_ultra.sh" gnome 2>&1 | tee "$LOG"
