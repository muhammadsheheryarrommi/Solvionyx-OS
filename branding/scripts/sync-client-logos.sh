#!/usr/bin/env bash
# Sync client logo deliverables into canonical paths (run before ISO build).
set -eu
set -o pipefail 2>/dev/null || true

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BRANDING_SRC="$(cd "$SCRIPT_DIR/.." && pwd)"
LOGO_DIR="$BRANDING_SRC/logo"

pick() {
  local f="$1"
  if [ -f "$LOGO_DIR/$f" ]; then
    echo "$LOGO_DIR/$f"
    return 0
  fi
  return 1
}

log() { echo "[sync-logos] $*"; }

[ -d "$LOGO_DIR" ] || { log "Missing $LOGO_DIR"; exit 1; }

# Client filenames → canonical repo names
# 1. Boot logo          → Plymouth + boot splash
# 2. For black background (dark UI) → OS default logo dark mode
# 3. For white background (light UI) → OS default logo light mode
# 4. Scroll Group 5     → Installer logo (Aurora wordmark)

if src="$(pick "Boot logo.png")"; then
  cp -f "$src" "$LOGO_DIR/solvionyx-boot-logo.png"
  mkdir -p "$BRANDING_SRC/plymouth/solvionyx" "$BRANDING_SRC/plymouth/solvionyx-aurora"
  cp -f "$src" "$BRANDING_SRC/plymouth/solvionyx/logo.png"
  cp -f "$src" "$BRANDING_SRC/plymouth/solvionyx-aurora/logo.png"
  log "Boot logo → Plymouth"
fi

if src="$(pick "OS default logo dark mode.png")"; then
  cp -f "$src" "$LOGO_DIR/solvionyx-logo.png"
  log "Dark-mode mark → solvionyx-logo.png"
fi

if src="$(pick "OS default logo light mode.png")"; then
  cp -f "$src" "$LOGO_DIR/solvionyx-logo-light.png"
  log "Light-mode mark → solvionyx-logo-light.png"
fi

if src="$(pick "Installer logo.png")"; then
  cp -f "$src" "$LOGO_DIR/solvionyx-installer-logo.png"
  mkdir -p "$BRANDING_SRC/calamares/branding/solvionyx"
  cp -f "$src" "$BRANDING_SRC/calamares/branding/solvionyx/logo.png"
  log "Installer / Scroll Group 5 → Calamares"
fi

if src="$(pick "Desktop icon.png")"; then
  cp -f "$src" "$LOGO_DIR/solvionyx-desktop-icon.png"
  log "Desktop icon cached"
fi

if src="$(pick "OS default logo dark mode.png")"; then
  cp -f "$src" "$BRANDING_SRC/calamares/branding/solvionyx/product.png" 2>/dev/null || true
fi

log "Done."
