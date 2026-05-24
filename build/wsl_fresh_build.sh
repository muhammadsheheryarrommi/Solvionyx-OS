#!/usr/bin/env bash
# Full clean + sync logos + GNOME ISO build (run in WSL as root).
set -eu
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

bash "$REPO_ROOT/build/clean_build_workspace.sh"

LOG="$REPO_ROOT/build-output-wsl-$(date +%Y%m%d-%H%M%S).log"
echo "[wsl_fresh_build] Logging to $LOG"

bash "$REPO_ROOT/branding/scripts/sync-client-logos.sh" || true

exec bash "$REPO_ROOT/build/builder_v6_ultra.sh" gnome 2>&1 | tee "$LOG"
