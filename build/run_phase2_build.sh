#!/usr/bin/env bash
# Phase 2 Foundation — GNOME ISO build (run inside WSL with sudo)
set -eu

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

LOG="$REPO_ROOT/build-output-phase2-$(date +%Y%m%d-%H%M%S).log"
echo "[run_phase2_build] Logging to $LOG"

if [ -f "$REPO_ROOT/branding/scripts/sync-client-logos.sh" ]; then
  bash "$REPO_ROOT/branding/scripts/sync-client-logos.sh" || true
fi

echo "[run_phase2_build] Starting builder (gnome)..."
exec sudo bash "$REPO_ROOT/build/builder_v6_ultra.sh" gnome 2>&1 | tee "$LOG"
