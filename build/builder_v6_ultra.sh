#!/usr/bin/env bash
# Solvionyx OS Aurora Builder v6 Ultra — All-in (Boot-safe + Calamares + Branding + OEM OOBE)
set -euo pipefail

###############################################################################
# HARD TEMP FIX — prevents dpkg/tar failures (host)
###############################################################################
export TMPDIR=/var/tmp
export TEMP=/var/tmp
export TMP=/var/tmp
export DPKG_TMPDIR=/var/tmp
export TAR_TMPDIR=/var/tmp
mkdir -p /tmp /var/tmp
sudo chmod 1777 /tmp /var/tmp 2>/dev/null || true

export GIT_TERMINAL_PROMPT=0

###############################################################################
# HELPERS
###############################################################################
log()  { echo "[BUILD] $*"; }
fail() { echo "[ERROR] $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1; }

###############################################################################
# PARAMETERS
###############################################################################
EDITION="${1:-gnome}"                # gnome | xfce | kde/plasma
BASE_FLAVOR="${BASE_FLAVOR:-debian}" # debian | ubuntu (future-ready)
DEBIAN_SUITE="${DEBIAN_SUITE:-bookworm}"
DEBIAN_MIRROR="${DEBIAN_MIRROR:-http://deb.debian.org/debian}"

DATE="$(date +%Y.%m.%d)"
ISO_NAME="Solvionyx-Aurora-${EDITION}-${DATE}"
SIGNED_NAME="secureboot-${ISO_NAME}.iso"

###############################################################################
# PATHS (repo-relative)
###############################################################################
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

BRANDING_SRC="$REPO_ROOT/branding"
CALAMARES_SRC="$REPO_ROOT/branding/calamares"
WELCOME_SRC="$REPO_ROOT/welcome-app"
SECUREBOOT_DIR="$REPO_ROOT/secureboot"
SOLVY_SRC="$REPO_ROOT/solvy"

###############################################################################
# BRANDING CANONICAL ASSETS
###############################################################################
LOGO_DIR="$BRANDING_SRC/logo"
sync_client_logos() {
  [ -d "$LOGO_DIR" ] || return 0
  if [ -f "$LOGO_DIR/Boot logo.png" ]; then
    cp -f "$LOGO_DIR/Boot logo.png" "$LOGO_DIR/solvionyx-boot-logo.png" 2>/dev/null || true
    mkdir -p "$BRANDING_SRC/plymouth/solvionyx" "$BRANDING_SRC/plymouth/solvionyx-aurora"
    cp -f "$LOGO_DIR/Boot logo.png" "$BRANDING_SRC/plymouth/solvionyx/logo.png" 2>/dev/null || true
    cp -f "$LOGO_DIR/Boot logo.png" "$BRANDING_SRC/plymouth/solvionyx-aurora/logo.png" 2>/dev/null || true
  fi
  [ -f "$LOGO_DIR/OS default logo dark mode.png" ] && \
    cp -f "$LOGO_DIR/OS default logo dark mode.png" "$LOGO_DIR/solvionyx-logo.png" 2>/dev/null || true
  [ -f "$LOGO_DIR/OS default logo light mode.png" ] && \
    cp -f "$LOGO_DIR/OS default logo light mode.png" "$LOGO_DIR/solvionyx-logo-light.png" 2>/dev/null || true
  [ -f "$LOGO_DIR/Installer logo.png" ] && \
    cp -f "$LOGO_DIR/Installer logo.png" "$LOGO_DIR/solvionyx-installer-logo.png" 2>/dev/null || true
  if [ -f "$LOGO_DIR/Installer logo.png" ]; then
    mkdir -p "$BRANDING_SRC/calamares/branding/solvionyx"
    cp -f "$LOGO_DIR/Installer logo.png" "$BRANDING_SRC/calamares/branding/solvionyx/logo.png" 2>/dev/null || true
  fi
  [ -f "$LOGO_DIR/Desktop icon.png" ] && \
    cp -f "$LOGO_DIR/Desktop icon.png" "$LOGO_DIR/solvionyx-desktop-icon.png" 2>/dev/null || true
}
sync_client_logos

SOLVIONYX_LOGO="$LOGO_DIR/solvionyx-logo.png"
[ -f "$SOLVIONYX_LOGO" ] || SOLVIONYX_LOGO="$LOGO_DIR/OS default logo dark mode.png"
[ -f "$SOLVIONYX_LOGO" ] || fail "Missing canonical logo: $LOGO_DIR/solvionyx-logo.png (or OS default logo dark mode.png)"

SOLVIONYX_BOOT_LOGO="$LOGO_DIR/solvionyx-boot-logo.png"
[ -f "$SOLVIONYX_BOOT_LOGO" ] || SOLVIONYX_BOOT_LOGO="$LOGO_DIR/Boot logo.png"

SOLVIONYX_INSTALLER_LOGO="$LOGO_DIR/solvionyx-installer-logo.png"
[ -f "$SOLVIONYX_INSTALLER_LOGO" ] || SOLVIONYX_INSTALLER_LOGO="$LOGO_DIR/Installer logo.png"

SOLVIONYX_DESKTOP_ICON="$LOGO_DIR/solvionyx-desktop-icon.png"
[ -f "$SOLVIONYX_DESKTOP_ICON" ] || SOLVIONYX_DESKTOP_ICON="$SOLVIONYX_LOGO"

AURORA_WALL="$BRANDING_SRC/wallpapers/aurora-default.png"
if [ ! -f "$AURORA_WALL" ]; then
  AURORA_WALL="$(ls "$BRANDING_SRC/wallpapers/"* 2>/dev/null | head -n1 || true)"
fi
: "${AURORA_WALL:=}"

###############################################################################
# DIRECTORIES
###############################################################################
BUILD_DIR="$HOME/solvionyx-build/solvionyx_build"
CHROOT_DIR="$BUILD_DIR/chroot"
ISO_DIR="$BUILD_DIR/iso"
LIVE_DIR="$ISO_DIR/live"
SIGNED_DIR="$BUILD_DIR/signed-iso"
UKI_DIR="$BUILD_DIR/uki"
ESP_IMG="$BUILD_DIR/efi.img"
ESP_SIZE_MB=256

VOLID="Solvionyx-${EDITION}-${DATE//./}"
VOLID="${VOLID:0:32}"

###############################################################################
# CI DETECTION
###############################################################################
if [ -n "${GITHUB_ACTIONS:-}" ]; then
  SKIP_SECUREBOOT=1
fi

###############################################################################
# CHROOT MOUNTS
###############################################################################
mount_chroot_fs() {
  log "Mounting /dev..."
  sudo mountpoint -q "$CHROOT_DIR/dev"      || sudo mount --bind /dev "$CHROOT_DIR/dev"
  log "Mounting /dev/pts..."
  sudo mountpoint -q "$CHROOT_DIR/dev/pts"  || sudo mount -t devpts devpts "$CHROOT_DIR/dev/pts"
  log "Mounting /proc..."
  sudo mountpoint -q "$CHROOT_DIR/proc"     || sudo mount -t proc proc "$CHROOT_DIR/proc"
  log "Mounting /sys..."
  sudo mountpoint -q "$CHROOT_DIR/sys"      || sudo mount -t sysfs sysfs "$CHROOT_DIR/sys"
  log "All chroot filesystems mounted successfully"
}

umount_chroot_fs() {
  sudo umount -lf "$CHROOT_DIR/sys"     2>/dev/null || true
  sudo umount -lf "$CHROOT_DIR/proc"    2>/dev/null || true
  sudo umount -lf "$CHROOT_DIR/dev/pts" 2>/dev/null || true
  sudo umount -lf "$CHROOT_DIR/dev"     2>/dev/null || true
}

trap 'umount_chroot_fs; fail "Build failed at line $LINENO"' ERR
trap 'umount_chroot_fs' EXIT

###############################################################################
# CHROOT EXEC WRAPPER
###############################################################################
chroot_sh() {
  # Allow passing a limited set of variables into env -i safely
  # Usage:
  #   chroot_sh VAR1="x" VAR2="y" <<'EOF' ... EOF
  local env_kv=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      *=*) env_kv+=("$1"); shift ;;
      *) break ;;
    esac
  done

  sudo chroot "$CHROOT_DIR" /usr/bin/env -i \
    HOME=/root \
    TERM="${TERM:-xterm}" \
    PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    EDITION="$EDITION" \
    "${env_kv[@]}" \
    bash -s
}

###############################################################################
# HOST DEPENDENCIES
###############################################################################
ensure_host_deps() {
  local missing=()
  for c in sudo debootstrap mksquashfs xorriso objcopy mkfs.fat dd sha256sum xz grub-mkstandalone; do
    need_cmd "$c" || missing+=("$c")
  done
  if (( ${#missing[@]} > 0 )); then
    sudo apt-get update
    sudo apt-get install -y \
      debootstrap squashfs-tools xorriso binutils dosfstools coreutils xz-utils \
      grub-efi-amd64-bin grub-common \
      gawk sed grep findutils
  fi

  # secureboot tools optional
  if ! need_cmd sbsign; then
    sudo apt-get update
    sudo apt-get install -y sbsigntool || true
  fi
}
ensure_host_deps

###############################################################################
# CLEAN
###############################################################################
log "Final cleanup (immutable-safe)"
set +e
umount_chroot_fs || true
sudo rm -rf "$BUILD_DIR" || true
set -e

###############################################################################
# RECREATE BUILD DIRECTORIES
###############################################################################
mkdir -p \
  "$BUILD_DIR" \
  "$CHROOT_DIR" \
  "$LIVE_DIR" \
  "$ISO_DIR/EFI/BOOT" \
  "$SIGNED_DIR" \
  "$UKI_DIR"

###############################################################################
# BOOTSTRAP (Debian)
###############################################################################
if [ "$BASE_FLAVOR" != "debian" ]; then
  log "BASE_FLAVOR=$BASE_FLAVOR not implemented yet — using Debian bookworm"
fi

log "Bootstrapping Debian ${DEBIAN_SUITE}"
# WSL2 WORKAROUND: Use mmdebstrap instead of debootstrap
# mmdebstrap is more reliable and has better error handling
log "Creating Debian base system with mmdebstrap..."
sudo mkdir -p "$CHROOT_DIR"

# Install debian keyring for GPG verification
export DEBIAN_FRONTEND=noninteractive

# Use mmdebstrap to create chroot directory directly
sudo mmdebstrap --variant=minbase \
  --keyring=/usr/share/keyrings/debian-archive-keyring.gpg \
  --include=systemd,systemd-sysv,udev,dbus,locales,sudo,wget,curl,ca-certificates,linux-image-amd64,tzdata,keyboard-configuration \
  --components=main,contrib,non-free-firmware \
  bookworm "$CHROOT_DIR" http://deb.debian.org/debian \
  || fail "mmdebstrap failed to create base system"
# Verify chroot was created successfully
if [ ! -f "$CHROOT_DIR/etc/debian_version" ]; then
  fail "mmdebstrap did not create a valid Debian system"
fi

log "Debian base system created successfully ($(cat $CHROOT_DIR/etc/debian_version))"
log "Debootstrap completed, creating mount points..."
sudo mkdir -p "$CHROOT_DIR"/{dev,dev/pts,proc,sys}
log "Mount points created, mounting filesystems..."
mount_chroot_fs

###############################################################################
# Ensure DNS works in chroot
###############################################################################
log "Ensuring resolv.conf in chroot"
if [ -f /etc/resolv.conf ]; then
  sudo cp -L /etc/resolv.conf "$CHROOT_DIR/etc/resolv.conf" || true
fi

###############################################################################
# FIX TEMP DIRS INSIDE CHROOT (dpkg/tar safety)
###############################################################################
log "Creating temporary directories in chroot..."
sudo mkdir -p \
  "$CHROOT_DIR/tmp" \
  "$CHROOT_DIR/var/tmp" \
  "$CHROOT_DIR/var/cache/apt/archives/partial" \
  "$CHROOT_DIR/var/lib/dpkg/tmp.ci"

log "Setting permissions on temporary directories..."
sudo chmod 1777 "$CHROOT_DIR/tmp" "$CHROOT_DIR/var/tmp"
sudo chmod 755 \
  "$CHROOT_DIR/var/cache/apt/archives" \
  "$CHROOT_DIR/var/cache/apt/archives/partial" \
  "$CHROOT_DIR/var/lib/dpkg" \
  "$CHROOT_DIR/var/lib/dpkg/tmp.ci"
log "Temporary directories configured"

###############################################################################
# APT SOURCES + FIRMWARE
###############################################################################
log "Configuring apt sources + firmware"

# Write script instead of using heredoc
cat > "$CHROOT_DIR/tmp/setup_apt.sh" <<'EOFAPT'
#!/bin/bash
set -e
cat > /etc/apt/sources.list <<'EOL'
deb http://deb.debian.org/debian bookworm main contrib non-free non-free-firmware
deb http://security.debian.org/debian-security bookworm-security main contrib non-free non-free-firmware
deb http://deb.debian.org/debian bookworm-updates main contrib non-free non-free-firmware
EOL

# Workaround for live-tools dpkg diversion conflict
# Remove any existing local diversion that conflicts with live-tools
dpkg-divert --remove /usr/sbin/update-initramfs 2>/dev/null || true
rm -f /usr/sbin/update-initramfs.disabled 2>/dev/null || true

apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y firmware-linux firmware-linux-nonfree firmware-iwlwifi || true
EOFAPT

chmod +x "$CHROOT_DIR/tmp/setup_apt.sh"
sudo chroot "$CHROOT_DIR" /tmp/setup_apt.sh
rm -f "$CHROOT_DIR/tmp/setup_apt.sh"

###############################################################################
# DESKTOP SELECTION
###############################################################################
LIVE_AUTOLOGIN_USER="liveuser"
DM_SERVICE=""

case "$EDITION" in
  gnome)
    DESKTOP_PKGS=(
      task-gnome-desktop
      gdm3
      # gnome-initial-setup REMOVED: causes first-login session abort on installed system
      gnome-software
      gnome-tweaks
      # gnome-shell-extension-dashtodock REMOVED: crashes gnome-shell (gir1.2-appindicator3-0.1 unavailable)
      # gnome-shell-extension-appindicator REMOVED: gir1.2-appindicator3-0.1 not in Debian Bookworm repos
    )
    DM_SERVICE="gdm3"
    ;;
  kde|plasma)
    DESKTOP_PKGS=(task-kde-desktop sddm plasma-discover)
    DM_SERVICE="sddm"
    ;;
  xfce)
    DESKTOP_PKGS=(task-xfce-desktop lightdm lightdm-gtk-greeter)
    DM_SERVICE="lightdm"
    ;;
  *)
    fail "Unknown edition: $EDITION"
    ;;
esac

###############################################################################
# BASE SYSTEM INSTALL (in chroot)
###############################################################################
mount_chroot_fs
DESKTOP_PKGS_STR="${DESKTOP_PKGS[*]}"

log "Installing base system + desktop + Calamares + live-boot"

# Create installation script inside chroot
cat > "$CHROOT_DIR/tmp/install_packages.sh" <<EOFSCRIPT
#!/bin/bash
# Don't exit on errors during package installation
set -o pipefail

echo "===== STARTING PACKAGE INSTALLATION SCRIPT ====="

# Prevent services from starting in chroot
cat > /usr/sbin/policy-rc.d <<'EOL'
#!/bin/sh
exit 101
EOL
chmod +x /usr/sbin/policy-rc.d

# Make dpkg faster
echo 'force-unsafe-io' > /etc/dpkg/dpkg.cfg.d/force-unsafe-io

# Ensure temp dirs
mkdir -p /tmp /var/tmp /var/cache/apt/archives/partial /var/lib/dpkg/tmp.ci
chmod 1777 /tmp /var/tmp
chmod 755 /var/cache/apt/archives /var/cache/apt/archives/partial /var/lib/dpkg /var/lib/dpkg/tmp.ci

# Disable kernel/initramfs triggers
dpkg-divert --add --rename --divert /usr/sbin/update-initramfs.disabled /usr/sbin/update-initramfs || true
ln -sf /bin/true /usr/sbin/update-initramfs
dpkg-divert --add --rename --divert /sbin/depmod.disabled /sbin/depmod || true
ln -sf /bin/true /sbin/depmod
# Disable update-grub to prevent kernel postinst hooks from running in chroot
dpkg-divert --add --rename --divert /usr/sbin/update-grub.disabled /usr/sbin/update-grub 2>/dev/null || true
ln -sf /bin/true /usr/sbin/update-grub

echo "===== UPDATING APT ====="
apt-get update

echo "===== INSTALLING PACKAGES (this takes 15-30 minutes) ====="
# Try to fix any broken packages first
apt-get install -f -y || true

# Main package installation with retries
RETRIES=3
ATTEMPT=0
while [ \$ATTEMPT -lt \$RETRIES ]; do
  ATTEMPT=\$((ATTEMPT + 1))
  echo "Package installation attempt \$ATTEMPT of \$RETRIES..."
  
  if DEBIAN_FRONTEND=noninteractive apt-get install -y --fix-broken --fix-missing \
    -o Dpkg::Options::="--force-confdef" \
    -o Dpkg::Options::="--force-confold" \
    -o Dpkg::Options::="--force-overwrite" \
    sudo systemd systemd-sysv \
    tzdata locales keyboard-configuration console-setup \
    linux-image-amd64 \
    grub-efi-amd64 grub-efi-amd64-bin \
    shim-signed \
    plymouth plymouth-themes \
    neofetch \
    fonts-inter fonts-noto fonts-noto-color-emoji \
    papirus-icon-theme \
    calamares \
    network-manager \
    xdg-utils \
    python3 python3-pyqt5 \
    curl ca-certificates unzip \
    timeshift \
    power-profiles-daemon \
    unattended-upgrades \
    apt-listchanges \
    fwupd \
    mesa-vulkan-drivers mesa-utils \
    firmware-linux firmware-linux-nonfree firmware-iwlwifi \
    live-boot live-boot-initramfs-tools live-config live-config-systemd \
    wmctrl \
    xserver-xorg-video-all \
    $DESKTOP_PKGS_STR; then
    echo "Package installation successful on attempt \$ATTEMPT"
    break
  else
    echo "Package installation failed on attempt \$ATTEMPT"
    if [ \$ATTEMPT -lt \$RETRIES ]; then
      echo "Running apt-get clean and update before retry..."
      apt-get clean
      apt-get update
      apt-get install -f -y || true
      sleep 2
    else
      echo "All retry attempts exhausted, continuing with partial installation..."
    fi
  fi
done

echo "===== PACKAGE INSTALLATION COMPLETE ====="

# VirtualBox guest packages (optional — not in Debian Bookworm main/contrib,
# available only via the Oracle VirtualBox APT repo; failure is non-fatal)
echo "[BUILD] Installing VirtualBox guest packages (best-effort)..."
DEBIAN_FRONTEND=noninteractive apt-get install -y \
  virtualbox-guest-x11 virtualbox-guest-utils 2>&1 | tail -5 || \
  echo "[BUILD] VirtualBox guest packages not available in current APT sources — skipping (non-fatal)"

# Verify tzdata immediately after package installation
if ! dpkg -l tzdata | grep -q '^ii'; then
  echo "CRITICAL: tzdata not installed, forcing installation..."
  DEBIAN_FRONTEND=noninteractive apt-get install -y --reinstall tzdata
fi

if [ ! -d /usr/share/zoneinfo ]; then
  echo "CRITICAL: /usr/share/zoneinfo missing after tzdata installation"
  exit 1
fi

TZ_COUNT=\$(find /usr/share/zoneinfo -type f | wc -l)
echo "✓ tzdata verified: \$TZ_COUNT timezone files"

# Install live-tools separately with conflict workaround
echo "Installing live-tools with conflict workaround..."
if ! DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends live-tools 2>&1 | tee /tmp/live-tools-install.log; then
  if grep -q "diversion.*clashes" /tmp/live-tools-install.log; then
    echo "Detected dpkg diversion conflict, applying workaround..."
    # Remove conflicting diversion and retry
    dpkg-divert --remove /usr/sbin/update-initramfs 2>/dev/null || true
    dpkg --configure -a
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends live-tools || echo "live-tools install failed, continuing without it..."
  fi
fi
echo "Skipping live-tools (broken package in Debian 12)"

# Restore kernel tools
#
# DIVERSION TRACE — why the real binary ends up at .disabled:
#   Step 1 (top of this script): dpkg-divert --add --local --rename
#           → real binary MOVED to /usr/sbin/update-initramfs.disabled
#   Step 2 (conflict workaround above): dpkg-divert --remove (NO --rename)
#           → divert RECORD removed but file stays at .disabled;
#             /usr/sbin/update-initramfs does NOT exist
#   Step 3 (live-tools install): live-tools adds its own divert record for
#           .orig.initramfs-tools; since source doesn't exist, no file moves;
#           live-tools places its no-op wrapper at /usr/sbin/update-initramfs
#   Step 4 (below): rm removes wrapper; --remove --rename tries to move
#           .orig.initramfs-tools back → file didn't exist → silent no-op
#   RESULT: real binary at .disabled, nothing at /usr/sbin/update-initramfs
#
# FIX: after all diversions are cleaned up, explicitly restore from .disabled.
rm -f /usr/sbin/update-initramfs
dpkg-divert --remove --rename /usr/sbin/update-initramfs 2>/dev/null || true
dpkg-divert --remove --rename --divert /usr/sbin/update-initramfs.disabled /usr/sbin/update-initramfs 2>/dev/null || true

# Explicitly restore real binary from any known backup location
if [ ! -f /usr/sbin/update-initramfs ] || [ -L /usr/sbin/update-initramfs ]; then
  for _src in /usr/sbin/update-initramfs.disabled \
              /usr/sbin/update-initramfs.orig.initramfs-tools \
              /usr/sbin/update-initramfs.distrib; do
    if [ -f "\$_src" ]; then
      cp "\$_src" /usr/sbin/update-initramfs
      chmod 755 /usr/sbin/update-initramfs
      echo "[BUILD] ✓ Restored real update-initramfs from \$_src"
      break
    fi
  done
fi

# Last resort: reinstall initramfs-tools with no active diversions
if [ ! -f /usr/sbin/update-initramfs ]; then
  echo "[BUILD] update-initramfs still missing — reinstalling initramfs-tools..."
  DEBIAN_FRONTEND=noninteractive apt-get install --reinstall -y initramfs-tools
fi

echo "[BUILD] update-initramfs binary: \$(head -1 /usr/sbin/update-initramfs 2>/dev/null | head -c 80)"

# Save .distrib backup for install-grub.sh to use at installed-system time
if [ -f /usr/sbin/update-initramfs ] && [ ! -L /usr/sbin/update-initramfs ]; then
  cp /usr/sbin/update-initramfs /usr/sbin/update-initramfs.distrib
  echo "[BUILD] ✓ Backed up real update-initramfs as update-initramfs.distrib"
fi

rm -f /sbin/depmod
dpkg-divert --remove --rename /sbin/depmod || true

# Restore update-grub
rm -f /usr/sbin/update-grub
dpkg-divert --remove --rename /usr/sbin/update-grub 2>/dev/null || true

# CRITICAL: Reconfigure live-boot-initramfs-tools now that update-initramfs is enabled
# This ensures the hooks are properly registered
echo "[BUILD] Reconfiguring live-boot-initramfs-tools to register hooks"
dpkg-reconfigure -f noninteractive live-boot-initramfs-tools || true

# Best-effort fixups
set +e
dpkg --configure -a
apt-get -f install -y
set -e

# Initramfs generation with live-boot hooks
echo "[BUILD] Generating initramfs with live-boot support"

# ---------------------------------------------------------------
# CRITICAL: Force BOOT=live so the live-boot-initramfs-tools hook
# actually copies /bin/live-boot and live scripts into the initramfs.
#
# The hook at /usr/share/initramfs-tools/hooks/live sources:
#   1. /etc/initramfs-tools/initramfs.conf
#   2. /etc/initramfs-tools/conf.d/* (alphabetical, LAST WINS)
# If ANY conf.d file sets BOOT=local (e.g. written by dpkg-reconfigure
# or apt postinst triggers), it overrides initramfs.conf and the hook
# exits without copying any live files.
#
# FIX: Write BOOT=live to conf.d/zz-solvionyx-live.conf — the zz-
# prefix guarantees it sorts last and wins over anything else in conf.d.
# ---------------------------------------------------------------

# 1. Set BOOT=live in initramfs.conf (base level)
sed -i 's/^BOOT=.*/BOOT=live/' /etc/initramfs-tools/initramfs.conf 2>/dev/null || true
grep -q '^BOOT=' /etc/initramfs-tools/initramfs.conf 2>/dev/null \
  || echo 'BOOT=live' >> /etc/initramfs-tools/initramfs.conf

# 2. Override all conf.d BOOT= entries and write a highest-priority override
mkdir -p /etc/initramfs-tools/conf.d
for _f in /etc/initramfs-tools/conf.d/*; do
  [ -f "\$_f" ] && sed -i 's/^BOOT=.*/BOOT=live/' "\$_f" 2>/dev/null || true
done
echo 'BOOT=live' > /etc/initramfs-tools/conf.d/zz-solvionyx-live.conf

# 3. Diagnostics — print everything the hook will actually see
echo "[BUILD] === initramfs-tools BOOT config ==="
echo "[BUILD] initramfs.conf:"; grep 'BOOT=' /etc/initramfs-tools/initramfs.conf || echo "  (no BOOT= line)"
echo "[BUILD] conf.d files:"
for _f in /etc/initramfs-tools/conf.d/*; do
  [ -f "\$_f" ] && echo "  \$_f: \$(grep 'BOOT=' \$_f 2>/dev/null || echo '(no BOOT= line)')"
done

# 4. Verify live-boot hook and binary are present
if [ ! -f /usr/share/initramfs-tools/hooks/live ]; then
  echo "[BUILD] ERROR: live-boot hooks not found — reinstalling..."
  DEBIAN_FRONTEND=noninteractive apt-get install -y live-boot live-boot-initramfs-tools || true
fi
if ! dpkg -s live-boot >/dev/null 2>&1; then
  echo "[BUILD] live-boot not installed — forcing install..."
  DEBIAN_FRONTEND=noninteractive apt-get install -y live-boot || true
fi
echo "[BUILD] live-boot package: \$(dpkg -s live-boot 2>/dev/null | grep '^Version:' || echo 'NOT INSTALLED')"
echo "[BUILD] hook exists: \$(test -f /usr/share/initramfs-tools/hooks/live && echo YES || echo NO)"

# 5. Generate initramfs with verbose output to confirm hook ran
rm -f /boot/initrd.img-*
if ls /boot/vmlinuz-* >/dev/null 2>&1; then
  for v in /boot/vmlinuz-*; do
    kver="\${v#/boot/vmlinuz-}"
    echo "[BUILD] Generating initramfs for \$kver (verbose)..."
    update-initramfs -v -c -k "\$kver" 2>&1 | grep -E 'live|BOOT|hook|Adding|ERROR|WARN' | head -40 || true
    echo "[BUILD] --- end verbose hook output ---"
    # Re-run without -v to actually produce the final initramfs cleanly
    update-initramfs -c -k "\$kver"
  done
fi

# 6. Verify /bin/live-boot is in the generated initramfs
LIVE_INITRD_OK=0
for initrd_path in /boot/initrd.img-*; do
  [ -f "\$initrd_path" ] || continue
  rm -rf /tmp/initrd-check
  unmkinitramfs "\$initrd_path" /tmp/initrd-check 2>/dev/null || true
  echo "[BUILD] initramfs \$initrd_path top-level dirs: \$(ls /tmp/initrd-check/ 2>/dev/null | tr '\n' ' ')"
  echo "[BUILD] initramfs main/ contents: \$(ls /tmp/initrd-check/main/ 2>/dev/null | tr '\n' ' ')"
  echo "[BUILD] initramfs main/scripts/: \$(ls /tmp/initrd-check/main/scripts/ 2>/dev/null | tr '\n' ' ')"
  if find /tmp/initrd-check -name 'live-boot' -o -name 'live' -type d 2>/dev/null | grep -q .; then
    echo "[BUILD] ✓ live-boot files found in initramfs: \$(find /tmp/initrd-check -name 'live-boot' -o \( -type d -name 'live' \) 2>/dev/null | head -5 | tr '\n' ' ')"
    LIVE_INITRD_OK=1
  else
    echo "[BUILD] ✗ NO live-boot files in initramfs: \$initrd_path"
    echo "[BUILD]   Full extracted tree (first 30 lines):"
    find /tmp/initrd-check -maxdepth 3 2>/dev/null | head -30 || true
  fi
  rm -rf /tmp/initrd-check
done

if [ "\$LIVE_INITRD_OK" != "1" ]; then
  echo "[BUILD] FATAL: initramfs missing live-boot files — ISO would kernel panic."
  exit 1
fi

echo "===== CHROOT INSTALLATION SCRIPT COMPLETE ====="
EOFSCRIPT

chmod +x "$CHROOT_DIR/tmp/install_packages.sh"

# Execute the script inside chroot
log "Executing package installation inside chroot..."
sudo chroot "$CHROOT_DIR" /tmp/install_packages.sh

# Clean up
rm -f "$CHROOT_DIR/tmp/install_packages.sh"

###############################################################################
# VERIFY CRITICAL PACKAGES
###############################################################################
log "Verifying critical packages are installed..."

# Check if tzdata is installed and timezone directory exists
if [ ! -d "$CHROOT_DIR/usr/share/zoneinfo" ]; then
  fail "CRITICAL: /usr/share/zoneinfo not found - tzdata not installed properly"
fi

# Verify key directories exist
for dir in /usr/share/zoneinfo /etc/sudoers.d /var/lib/dpkg; do
  if [ ! -d "$CHROOT_DIR$dir" ]; then
    fail "CRITICAL: Required directory $dir missing from chroot"
  fi
done

# Verify tzdata package is actually installed
if ! sudo chroot "$CHROOT_DIR" dpkg -l tzdata | grep -q '^ii'; then
  log "WARNING: tzdata package not properly installed, forcing installation..."
  sudo chroot "$CHROOT_DIR" apt-get install -y --reinstall tzdata || fail "Failed to install tzdata"
fi

log "✓ All critical packages and directories verified"

###############################################################################
# OS IDENTITY (Solvionyx — user-facing name and logos only)
###############################################################################
log "Writing Solvionyx OS identity"
chroot_sh <<'EOF'
set -e
# Also update /etc/issue for GDM display manager branding
echo 'Solvionyx OS Aurora' > /etc/issue
echo 'Solvionyx OS Aurora' > /etc/issue.net

cat > /usr/lib/os-release <<'EOL'
NAME="Solvionyx OS"
PRETTY_NAME="Solvionyx OS Aurora"
ID=solvionyx
VERSION="Aurora"
VERSION_ID=aurora
HOME_URL="https://solviony.com"
SUPPORT_URL="https://solviony.com/support"
BUG_REPORT_URL="https://github.com/solviony/Solvionyx-OS/issues"
LOGO=solvionyx
EOL
# Force symlink so /etc/os-release always reflects Solvionyx branding
rm -f /etc/os-release
ln -sf /usr/lib/os-release /etc/os-release

# Override /etc/debian_version so tools like neofetch/screenfetch
# and 'cat /etc/debian_version' show Solvionyx, not "12.x"
echo "aurora" > /etc/debian_version

# Replace default Debian MOTD with Solvionyx branding
cat > /etc/motd <<'MOTD'

  ███████╗ ██████╗ ██╗    ██╗   ██╗██╗ ██████╗ ███╗   ██╗██╗   ██╗██╗  ██╗
  ██╔════╝██╔═══██╗██║    ██║   ██║██║██╔═══██╗████╗  ██║╚██╗ ██╔╝╚██╗██╔╝
  ███████╗██║   ██║██║    ██║   ██║██║██║   ██║██╔██╗ ██║ ╚████╔╝  ╚███╔╝ 
  ╚════██║██║   ██║██║    ╚██╗ ██╔╝██║██║   ██║██║╚██╗██║  ╚██╔╝   ██╔██╗ 
  ███████║╚██████╔╝███████╗╚████╔╝ ██║╚██████╔╝██║ ╚████║   ██║   ██╔╝ ██╗
  ╚══════╝ ╚═════╝ ╚══════╝ ╚═══╝  ╚═╝ ╚═════╝ ╚═╝  ╚═══╝   ╚═╝   ╚═╝  ╚═╝

  Welcome to Solvionyx OS Aurora
  https://solviony.com

MOTD

# Disable Debian's dynamic MOTD scripts that print Debian branding
chmod -x /etc/update-motd.d/* 2>/dev/null || true

# Set hostname so GDM shows "solvionyx" not "debian" or "debian 12"
echo 'solvionyx' > /etc/hostname
printf '127.0.0.1\tlocalhost\n127.0.1.1\tsolvionyx\n' > /etc/hosts

cat > /etc/lsb-release <<'EOL'
DISTRIB_ID=Solvionyx
DISTRIB_RELEASE=Aurora
DISTRIB_CODENAME=aurora
DISTRIB_DESCRIPTION="Solvionyx OS Aurora"
EOL
# FORCE live-boot to mount ISO as live medium (CRITICAL FOR CALAMARES)

mkdir -p /etc/live/boot.conf.d

cat > /etc/live/boot.conf.d/01-medium.conf <<'EOL'
LIVE_MEDIA_PATH="/live"
LIVE_MEDIA=removable
EOL

# Shellprocess module configs will be copied from repository later
# (branding/calamares/modules/shellprocess-*.conf)
mkdir -p /etc/calamares/modules
EOF

###############################################################################
    ###############################################################################
log "Installing Solvionyx logo + wallpapers + GNOME overrides"
sudo install -d "$CHROOT_DIR/usr/share/pixmaps"
sudo install -m 0644 "$SOLVIONYX_LOGO" "$CHROOT_DIR/usr/share/pixmaps/solvionyx.png"
if [ -f "$LOGO_DIR/solvionyx-logo-light.png" ]; then
  sudo install -m 0644 "$LOGO_DIR/solvionyx-logo-light.png" \
    "$CHROOT_DIR/usr/share/pixmaps/solvionyx-light.png"
fi
sudo install -d "$CHROOT_DIR/usr/share/icons/hicolor/256x256/apps"
sudo install -d "$CHROOT_DIR/usr/share/icons/hicolor/48x48/apps"
sudo install -d "$CHROOT_DIR/usr/share/icons/hicolor/128x128/apps"
sudo install -m 0644 "$SOLVIONYX_DESKTOP_ICON" "$CHROOT_DIR/usr/share/icons/hicolor/256x256/apps/solvionyx.png"
sudo install -m 0644 "$SOLVIONYX_DESKTOP_ICON" "$CHROOT_DIR/usr/share/icons/hicolor/128x128/apps/solvionyx.png"
sudo install -m 0644 "$SOLVIONYX_LOGO" "$CHROOT_DIR/usr/share/icons/hicolor/48x48/apps/solvionyx.png"

sudo install -d "$CHROOT_DIR/usr/share/backgrounds/solvionyx"
sudo cp -a "$BRANDING_SRC/wallpapers/." "$CHROOT_DIR/usr/share/backgrounds/solvionyx/" || true

if [ "$EDITION" = "gnome" ]; then
  sudo install -d "$CHROOT_DIR/usr/share/glib-2.0/schemas"
  sudo cp "$BRANDING_SRC/gnome/"*.override "$CHROOT_DIR/usr/share/glib-2.0/schemas/" 2>/dev/null || true
  chroot_sh <<'EOF'
set -e
glib-compile-schemas /usr/share/glib-2.0/schemas >/dev/null 2>&1 || true
gtk-update-icon-cache -f /usr/share/icons/hicolor >/dev/null 2>&1 || true
EOF
fi

###############################################################################
# GRUB THEME (Solvionyx Aurora)
###############################################################################
log "Installing Solvionyx GRUB theme"
if [ -d "$BRANDING_SRC/grub/Solvionyx-Aurora" ]; then
  sudo install -d "$CHROOT_DIR/usr/share/grub/themes/Solvionyx-Aurora"
  sudo cp -a "$BRANDING_SRC/grub/Solvionyx-Aurora/." \
    "$CHROOT_DIR/usr/share/grub/themes/Solvionyx-Aurora/" 2>/dev/null || true
  log "✓ GRUB theme directory copied"
fi
if [ -f "$BRANDING_SRC/grub/background.png" ]; then
  sudo install -m 0644 "$BRANDING_SRC/grub/background.png" \
    "$CHROOT_DIR/usr/share/grub/themes/Solvionyx-Aurora/background.png" 2>/dev/null || true
fi
# Write /etc/default/grub — PURE TEXT MODE, no theme, os-prober disabled
# This is baked into the squashfs so update-grub/grub-mkconfig always use safe defaults
sudo tee "$CHROOT_DIR/etc/default/grub" >/dev/null <<'GRUBEOF'
GRUB_DEFAULT=0
GRUB_TIMEOUT=5
GRUB_DISTRIBUTOR="Solvionyx"
GRUB_CMDLINE_LINUX_DEFAULT="quiet splash"
GRUB_CMDLINE_LINUX=""
GRUB_TERMINAL="console"
GRUB_GFXPAYLOAD_LINUX="keep"
GRUB_DISABLE_OS_PROBER=true
GRUB_DISABLE_RECOVERY="false"
GRUBEOF
log "✓ GRUB config written (text-only, os-prober disabled)"

###############################################################################
# ICON THEME — Papirus + defaults
###############################################################################
log "Setting Papirus icon theme as default"
if [ "$EDITION" = "gnome" ]; then
  # Set via gschema override
  sudo tee "$CHROOT_DIR/usr/share/glib-2.0/schemas/02-solvionyx-icons.gschema.override" >/dev/null <<'ICONEOF'
[org.gnome.desktop.interface]
icon-theme='Papirus-Dark'
gtk-theme='Adwaita-dark'
cursor-theme='Adwaita'
ICONEOF
  chroot_sh <<'EOF'
glib-compile-schemas /usr/share/glib-2.0/schemas >/dev/null 2>&1 || true
EOF
  log "✓ Papirus-Dark icon theme set as default"

  # Locale generation for live session — en_US.UTF-8 must be generated or GNOME
  # Terminal and other apps emit "cannot set LC_*" errors.
  sudo sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' "$CHROOT_DIR/etc/locale.gen" 2>/dev/null || true
  grep -q 'en_US.UTF-8 UTF-8' "$CHROOT_DIR/etc/locale.gen" 2>/dev/null \
    || echo 'en_US.UTF-8 UTF-8' | sudo tee -a "$CHROOT_DIR/etc/locale.gen" >/dev/null
  chroot_sh <<'EOF'
locale-gen en_US.UTF-8
update-locale LANG=en_US.UTF-8
EOF
  sudo tee "$CHROOT_DIR/etc/default/locale" >/dev/null <<'LOCEOF'
LANG=en_US.UTF-8
LANGUAGE=en_US:en
LC_ALL=en_US.UTF-8
LOCEOF
  log "✓ en_US.UTF-8 locale generated in squashfs"

  # Force GNOME to use Xorg (not Wayland) — required for VirtualBox vmwgfx compatibility.
  # vmwgfx (VMSVGA driver) does not support GNOME Wayland compositor, causing "Oh no!" crash.
  #
  # SESSION NAME FIX: Debian Bookworm ships /usr/share/xsessions/gnome.desktop (Xorg) and
  # /usr/share/wayland-sessions/gnome.desktop (Wayland).  There is NO gnome-xorg.desktop.
  # Using Session=gnome-xorg causes GDM to fall back to Wayland → crash.
  # Use Session=gnome; WaylandEnable=false in GDM config ensures the Xorg variant is used.
  sudo tee "$CHROOT_DIR/usr/share/glib-2.0/schemas/01-solvionyx-session.gschema.override" >/dev/null <<'SESSIONEOF'
[org.gnome.desktop.session]
session-name='gnome'
SESSIONEOF
  chroot_sh <<'EOF'
glib-compile-schemas /usr/share/glib-2.0/schemas >/dev/null 2>&1 || true

# Set default Xorg session for liveuser via AccountsService.
# Session=gnome maps to /usr/share/xsessions/gnome.desktop (Xorg) when WaylandEnable=false.
mkdir -p /var/lib/AccountsService/users
cat > /var/lib/AccountsService/users/liveuser <<ACCT
[User]
Session=gnome
XSession=gnome
SystemAccount=false
ACCT

# Create a gnome-xorg.desktop symlink so any old references to gnome-xorg also work
mkdir -p /usr/share/xsessions
ln -sf /usr/share/xsessions/gnome.desktop /usr/share/xsessions/gnome-xorg.desktop 2>/dev/null || true

# GNOME Shell extensions crash the shell if they fail to initialise.
# Pre-seed liveuser dconf to disable all extensions for the live session.
# The user can re-enable them from GNOME Tweaks once they install.
mkdir -p /home/liveuser/.config/dconf
cat > /tmp/liveuser-dconf-overrides.ini <<'DCONF'
[org/gnome/shell]
enabled-extensions=@as []
disable-user-extensions=false

[org/gnome/desktop/session]
session-name='gnome'
DCONF
INI=/tmp/liveuser-dconf-overrides.ini
if command -v dconf >/dev/null 2>&1; then
  HOME=/home/liveuser DBUS_SESSION_BUS_ADDRESS= dconf load / < "$INI" 2>/dev/null || true
fi
# Also write a keyfile that will be loaded by dconf on first login
mkdir -p /etc/dconf/db/local.d
cat > /etc/dconf/db/local.d/00-solvionyx-extensions <<'EXTEOF'
[org/gnome/shell]
enabled-extensions=@as []
EXTEOF
mkdir -p /etc/dconf/profile
cat > /etc/dconf/profile/user <<'PROFEOF'
user-db:user
system-db:local
PROFEOF
dconf update 2>/dev/null || true
EOF
  log "✓ GNOME Xorg session forced (Wayland disabled for VirtualBox compatibility)"
fi

###############################################################################
# FONTS — Inter + Noto as system default
###############################################################################
log "Setting Inter as default system font"
if [ "$EDITION" = "gnome" ]; then
  sudo tee "$CHROOT_DIR/usr/share/glib-2.0/schemas/03-solvionyx-fonts.gschema.override" >/dev/null <<'FONTEOF'
[org.gnome.desktop.interface]
font-name='Inter 11'
document-font-name='Inter 11'
monospace-font-name='Noto Mono 11'

[org.gnome.desktop.wm.preferences]
titlebar-font='Inter Bold 11'
FONTEOF
  chroot_sh <<'EOF'
glib-compile-schemas /usr/share/glib-2.0/schemas >/dev/null 2>&1 || true
EOF
  log "✓ Inter font set as default"
fi

# System-wide fontconfig defaults
sudo install -d "$CHROOT_DIR/etc/fonts/conf.d"
sudo tee "$CHROOT_DIR/etc/fonts/local.conf" >/dev/null <<'FCEOF'
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
<fontconfig>
  <alias>
    <family>sans-serif</family>
    <prefer><family>Inter</family><family>Noto Sans</family></prefer>
  </alias>
  <alias>
    <family>serif</family>
    <prefer><family>Noto Serif</family></prefer>
  </alias>
  <alias>
    <family>monospace</family>
    <prefer><family>Noto Mono</family></prefer>
  </alias>
</fontconfig>
FCEOF
log "✓ Fontconfig defaults written"

###############################################################################
# NEOFETCH — Solvionyx branding
###############################################################################
log "Configuring neofetch branding"
sudo install -d "$CHROOT_DIR/etc/neofetch"
if [ -f "$BRANDING_SRC/neofetch/solvionyx.txt" ]; then
  sudo install -m 0644 "$BRANDING_SRC/neofetch/solvionyx.txt" \
    "$CHROOT_DIR/etc/neofetch/solvionyx.txt"
fi
sudo tee "$CHROOT_DIR/etc/neofetch/config.conf" >/dev/null <<'NEOF'
print_info() {
    info title
    info underline
    info "OS" distro
    info "Kernel" kernel
    info "Uptime" uptime
    info "Packages" packages
    info "Shell" shell
    info "Resolution" resolution
    info "DE" de
    info "WM" wm
    info "Theme" theme
    info "Icons" icons
    info "Terminal" term
    info "CPU" cpu
    info "GPU" gpu
    info "Memory" memory
    info cols
}
distro_shorthand="off"
os_arch="on"
kernel_shorthand="on"
uptime_shorthand="on"
memory_percent="on"
package_managers="on"
image_backend="ascii"
ascii_file="/etc/neofetch/solvionyx.txt"
colors=(4 6 1 8 8 6)
bold="on"
underline_enabled="on"
separator=":"
NEOF

# Also set a system-wide neofetch alias so it shows correct branding
sudo tee "$CHROOT_DIR/etc/profile.d/solvionyx-neofetch.sh" >/dev/null <<'SHEOF'
alias neofetch='neofetch --config /etc/neofetch/config.conf'
SHEOF
sudo chmod 644 "$CHROOT_DIR/etc/profile.d/solvionyx-neofetch.sh"
log "✓ Neofetch configured"

###############################################################################
# APP LAUNCHER — rename/rebrand key entries
###############################################################################
log "Rebranding app launcher entries"
chroot_sh <<'EOF'
set -e
# Ensure Solviony Store desktop file is in place
install -d /usr/share/applications

# Update Files app name to match branding expectation
for f in /usr/share/applications/org.gnome.Nautilus.desktop \
          /usr/share/applications/nautilus.desktop; do
  [ -f "$f" ] || continue
  if grep -q '^GenericName=' "$f"; then
    sed -i 's/^GenericName=.*/GenericName=Files/' "$f" || true
  fi
done

# Set distributor logo for GNOME About
if [ -f /usr/share/pixmaps/solvionyx.png ]; then
  cp /usr/share/pixmaps/solvionyx.png /usr/share/pixmaps/distributor-logo.png || true
  cp /usr/share/pixmaps/solvionyx.png /usr/share/icons/hicolor/256x256/apps/distributor-logo.png 2>/dev/null || true
fi

# Update /etc/issue and /etc/issue.net
echo "Solvionyx OS Aurora — \n \l" > /etc/issue
echo "Solvionyx OS Aurora" > /etc/issue.net

gtk-update-icon-cache -f /usr/share/icons/hicolor >/dev/null 2>&1 || true
EOF
log "✓ App launcher entries updated"

###############################################################################
# VISUAL SYNC — Plymouth → GDM → Desktop (Solvionyx Aurora)
###############################################################################
if [ "$EDITION" = "gnome" ]; then
  log "Syncing Plymouth → GDM → Desktop visuals     (Solvionyx Aurora)"

  # Canonical paths inside target
  AURORA_BG="/usr/share/backgrounds/solvionyx/aurora-default.png"
  LOGO="/usr/share/pixmaps/solvionyx.png"

  # NOTE: This tee is the FINAL write to /etc/environment — ALL display/X11 vars
  # MUST be included here. The earlier GNOME Xorg section appends CLUTTER_BACKEND
  # but this tee replaces the file, so we bake all required vars in together.
  sudo tee "$CHROOT_DIR/etc/environment" >/dev/null <<EOF
AURORA_BG=$AURORA_BG
SOLVIONYX_LOGO=$LOGO
CLUTTER_BACKEND=x11
GDK_BACKEND=x11
XDG_SESSION_TYPE=x11
LIBGL_ALWAYS_SOFTWARE=1
QT_QPA_PLATFORM=xcb
EOF

  # /etc/gdm3/environment — read by GDM before launching any session.
  sudo mkdir -p "$CHROOT_DIR/etc/gdm3"
  sudo tee "$CHROOT_DIR/etc/gdm3/environment" >/dev/null <<'GDMENVEOF'
LIBGL_ALWAYS_SOFTWARE=1
GDK_BACKEND=x11
CLUTTER_BACKEND=x11
XDG_SESSION_TYPE=x11
QT_QPA_PLATFORM=xcb
GDMENVEOF

  # /etc/gdm3/daemon.conf — extra WaylandEnable=false guard (some GDM versions read this
  # in addition to custom.conf; belt-and-suspenders for VirtualBox vmwgfx compatibility).
  sudo tee "$CHROOT_DIR/etc/gdm3/daemon.conf" >/dev/null <<'GDMDAEMON'
[daemon]
WaylandEnable=false
GDMDAEMON

  # /etc/X11/Xsession.d/99-solvionyx-env — system-wide env injection for every X session.
  # This runs INSIDE the X session startup script before gnome-shell, regardless of PAM
  # timing or /etc/gdm3/environment support. Most reliable propagation method.
  sudo mkdir -p "$CHROOT_DIR/etc/X11/Xsession.d"
  sudo tee "$CHROOT_DIR/etc/X11/Xsession.d/99-solvionyx-env" >/dev/null <<'XSESSIONEOF'
# Solvionyx OS — software rendering + X11 backend (VirtualBox safe)
export LIBGL_ALWAYS_SOFTWARE=1
export GDK_BACKEND=x11
export CLUTTER_BACKEND=x11
export XDG_SESSION_TYPE=x11
export QT_QPA_PLATFORM=xcb
XSESSIONEOF
  sudo chmod +x "$CHROOT_DIR/etc/X11/Xsession.d/99-solvionyx-env"

  # PAM exec session hook — GDM3 removed PostLogin/PostSession directory support
  # (that was GDM2). The correct GDM3 mechanism is pam_exec.so in the PAM stack.
  # This script runs as root inside the PAM session context before the user's
  # session environment is built, making it the most reliable cleanup point.
  sudo mkdir -p "$CHROOT_DIR/usr/lib/solvionyx"
  sudo tee "$CHROOT_DIR/usr/lib/solvionyx/gdm-pam-fix.sh" >/dev/null <<'PAMFIXEOF'
#!/bin/bash
# Solvionyx GDM3 PAM session hook — called by pam_exec.so, runs as root
[ -z "$PAM_USER" ] && exit 0
[ "$PAM_USER" = "root" ] && exit 0
USER_HOME="/home/$PAM_USER"
[ -d "$USER_HOME" ] || exit 0
USER_UID=$(id -u "$PAM_USER" 2>/dev/null) || exit 0
[ "$USER_UID" -lt 1000 ] && exit 0
USER_GID=$(id -g "$PAM_USER" 2>/dev/null) || USER_GID="$USER_UID"

# Remove stale X authority files from any previous failed session
rm -f "$USER_HOME/.Xauthority" "$USER_HOME/.ICEauthority" 2>/dev/null || true

# Fix any root-owned files in home (quick scan, max 4 levels)
find "$USER_HOME" -maxdepth 4 ! -user "$PAM_USER" \
  -exec chown "${USER_UID}:${USER_GID}" {} + 2>/dev/null || true

exit 0
PAMFIXEOF
  sudo chmod 755 "$CHROOT_DIR/usr/lib/solvionyx/gdm-pam-fix.sh"

  # Inject pam_exec into GDM3 PAM stacks (gdm3-password and gdm3-autologin)
  for PAMF in "$CHROOT_DIR/etc/pam.d/gdm3-password" \
              "$CHROOT_DIR/etc/pam.d/gdm3-autologin"; do
    [ -f "$PAMF" ] || continue
    grep -q 'gdm-pam-fix' "$PAMF" && continue
    echo 'session optional pam_exec.so quiet /usr/lib/solvionyx/gdm-pam-fix.sh' \
      | sudo tee -a "$PAMF" >/dev/null
  done

  # IMPORTANT: pass vars into env -i chroot
  chroot_sh AURORA_BG="$AURORA_BG" SOLVIONYX_LOGO="$LOGO" <<'EOF'
set -e

AURORA_BG="${AURORA_BG:-/usr/share/backgrounds/solvionyx/aurora-default.png}"
LOGO="${SOLVIONYX_LOGO:-/usr/share/pixmaps/solvionyx.png}"

if [ ! -f "$AURORA_BG" ]; then
  ALT="$(ls /usr/share/backgrounds/solvionyx/* 2>/dev/null | head -n1 || true)"
  [ -n "$ALT" ] && AURORA_BG="$ALT"
fi

mkdir -p /etc/dconf/db/gdm.d

# NOTE: heredoc must allow $LOGO / $AURORA_BG to expand (do not wrap in single quotes).
cat > /etc/dconf/db/gdm.d/02-solvionyx-visuals <<EOGDM
[org/gnome/login-screen]
logo='file://${LOGO}'
banner-message-enable=false
disable-user-list=false

[org/gnome/desktop/background]
picture-uri='file://${AURORA_BG}'
picture-uri-dark='file://${AURORA_BG}'
primary-color='#050b18'
secondary-color='#050b18'
EOGDM

dconf update || true

mkdir -p /etc/gnome-shell
cat > /etc/gnome-shell/solvionyx-gdm.css <<EOL
#lockDialogGroup {
  background: #081a33 url("file://$AURORA_BG");
  background-size: cover;
  background-repeat: no-repeat;
  background-position: center;
}
.login-dialog {
  background-color: rgba(8, 26, 51, 0.55);
  border-radius: 14px;
}
#lockDialogGroup .login-dialog::before {
  content: "";
  display: block;
  width: min(440px, 85vw);
  max-width: 100%;
  height: 96px;
  margin: 0 auto 20px auto;
  background-image: url("file://$LOGO");
  background-repeat: no-repeat;
  background-position: center center;
  background-size: contain;
}
EOL

mkdir -p /etc/dconf/db/local.d
cat > /etc/dconf/db/local.d/02-solvionyx-desktop <<EOLOC
[org/gnome/desktop/background]
picture-uri='file://${AURORA_BG}'
picture-uri-dark='file://${AURORA_BG}'
EOLOC

dconf update || true
EOF
fi

###############################################################################
# GDM THEME OVERRIDE — Solvionyx (CSS, update-safe)
###############################################################################
log "Installing Solvionyx GDM theme override (CSS)"
if [ "$EDITION" = "gnome" ]; then
  chroot_sh <<'EOF'
set -e
mkdir -p /etc/gnome-shell

# Always rewrite — never skip. desktop-base may have written gdm3.css
# under /usr/share/gnome-shell/theme/; our override at /etc/gnome-shell/
# takes precedence in GDM3 on Debian Bookworm.
cat > /etc/gnome-shell/solvionyx-gdm.css <<'EOL'
/* Solvionyx OS Aurora — GDM theme override */
/* Palette: cyan #2dd4ff / purple #8b5cf6 (client Scroll Group 5) */

#lockDialogGroup,
.login-dialog,
.unlock-dialog,
.login-dialog-button-box,
stage {
  background-color: #050b18;
  background-image: none;
  background-size: cover;
}
.login-dialog {
  border-radius: 20px;
  padding: 32px;
  background-color: rgba(5, 11, 24, 0.92);
  border: 1px solid rgba(45, 212, 255, 0.25);
}
.button,
.login-dialog-button {
  border-radius: 12px;
  background-color: #0d3d5c;
  color: #ffffff;
}
.button:hover { background-color: #155e8a; }
.login-dialog-label,
.login-dialog-prompt-label { color: #ffffff; }
.user-icon {
  border-radius: 999px;
  background-color: #0a2a5a;
}
EOL

# Symlink into the GDM theme directory so it is picked up unconditionally
mkdir -p /usr/share/gnome-shell/theme
ln -sf /etc/gnome-shell/solvionyx-gdm.css \
        /usr/share/gnome-shell/theme/gdm3.css 2>/dev/null || \
  cp /etc/gnome-shell/solvionyx-gdm.css /usr/share/gnome-shell/theme/gdm3.css

EOF
fi

###############################################################################
# SOLVIONY STORE (hide GNOME Software launcher)
###############################################################################
if [ "$EDITION" = "gnome" ]; then
  log "Rebranding GNOME Software (hide original launcher)"
  chroot_sh <<'EOF'
set -e
if [ -f /usr/share/applications/org.gnome.Software.desktop ]; then
  if grep -q '^NoDisplay=' /usr/share/applications/org.gnome.Software.desktop; then
    sed -i 's/^NoDisplay=.*/NoDisplay=true/' /usr/share/applications/org.gnome.Software.desktop || true
  else
    printf '\nNoDisplay=true\n' >> /usr/share/applications/org.gnome.Software.desktop
  fi
fi
EOF
fi

###############################################################################
# SOLVIONYX CONTROL CENTER (optional files)
###############################################################################
log "Installing Solvionyx Control Center (if present)"
sudo install -d "$CHROOT_DIR/usr/share/solvionyx/control-center"
sudo cp -a "$REPO_ROOT/control-center/." "$CHROOT_DIR/usr/share/solvionyx/control-center/" 2>/dev/null || true
sudo chmod +x "$CHROOT_DIR/usr/share/solvionyx/control-center/solvionyx-control-center.py" 2>/dev/null || true
sudo install -d "$CHROOT_DIR/usr/share/applications"
sudo install -m 0644 "$REPO_ROOT/control-center/solvionyx-control-center.desktop" \
  "$CHROOT_DIR/usr/share/applications/solvionyx-control-center.desktop" 2>/dev/null || true

###############################################################################
# KDE / XFCE login greeter branding (Phase 2 Foundation)
###############################################################################
if [ "$EDITION" = "kde" ] || [ "$EDITION" = "plasma" ]; then
  log "Installing SDDM greeter branding (KDE)"
  if [ -f "$BRANDING_SRC/sddm/solvionyx.conf" ]; then
    sudo install -d "$CHROOT_DIR/etc/sddm.conf.d"
    sudo install -m 0644 "$BRANDING_SRC/sddm/solvionyx.conf" \
      "$CHROOT_DIR/etc/sddm.conf.d/solvionyx.conf"
  fi
fi
if [ "$EDITION" = "xfce" ]; then
  log "Installing LightDM GTK greeter branding (XFCE)"
  if [ -f "$BRANDING_SRC/lightdm/lightdm-gtk-greeter.conf" ]; then
    sudo install -d "$CHROOT_DIR/etc/lightdm"
    sudo install -m 0644 "$BRANDING_SRC/lightdm/lightdm-gtk-greeter.conf" \
      "$CHROOT_DIR/etc/lightdm/lightdm-gtk-greeter.conf"
  fi
fi

# ===== PHASE 3 START — AI ASSISTANT & BACKGROUND SERVICE =====
log "Installing Solvionyx AI Assistant (Solvy)"

# Install Python dependencies (including notifications and app indicator)
sudo chroot "$CHROOT_DIR" /bin/bash -c "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends python3 python3-gi gir1.2-gtk-3.0 gir1.2-notify-0.7 gir1.2-appindicator3-0.1 libnotify-bin 2>&1 || true"

# Create AI service directory
sudo install -d "$CHROOT_DIR/opt/solvionyx-ai"
sudo install -d "$CHROOT_DIR/etc/solvionyx"

# Helper function to copy and fix line endings (CRLF → LF)
copy_unix_file() {
  local src="$1"
  local dst="$2"
  local mode="$3"
  # Convert Windows line endings to Unix (CRITICAL for shebang lines)
  sed 's/\r$//' "$src" | sudo tee "$dst" >/dev/null
  sudo chmod "$mode" "$dst"
}

# Core AI service files
if [ -f "$REPO_ROOT/solviony-ai/ai_service.py" ]; then
  copy_unix_file "$REPO_ROOT/solviony-ai/ai_service.py" "$CHROOT_DIR/opt/solvionyx-ai/ai_service.py" 755
  log "✓ AI service copied (line endings fixed)"
else
  log "✗ WARNING: ai_service.py not found at $REPO_ROOT/solviony-ai/"
fi

if [ -f "$REPO_ROOT/solviony-ai/ai_launcher.py" ]; then
  copy_unix_file "$REPO_ROOT/solviony-ai/ai_launcher.py" "$CHROOT_DIR/opt/solvionyx-ai/ai_launcher.py" 755
  log "✓ AI launcher copied (line endings fixed)"
else
  log "✗ WARNING: ai_launcher.py not found"
fi

# Phase 2 enhancements - CLI tool
if [ -f "$REPO_ROOT/solviony-ai/solvy-cli.py" ]; then
  copy_unix_file "$REPO_ROOT/solviony-ai/solvy-cli.py" "$CHROOT_DIR/usr/local/bin/solvy" 755
  log "✓ CLI tool installed (solvy command, line endings fixed)"
else
  log "✗ WARNING: solvy-cli.py not found"
fi

# Phase 2 - Quick dialog (global hotkey)
if [ -f "$REPO_ROOT/solviony-ai/solvy-quick.py" ]; then
  copy_unix_file "$REPO_ROOT/solviony-ai/solvy-quick.py" "$CHROOT_DIR/opt/solvionyx-ai/solvy-quick.py" 755
  log "✓ Quick dialog copied (line endings fixed)"
else
  log "✗ WARNING: solvy-quick.py not found"
fi

# Phase 2 - System tray icon
if [ -f "$REPO_ROOT/solviony-ai/solvy-tray.py" ]; then
  copy_unix_file "$REPO_ROOT/solviony-ai/solvy-tray.py" "$CHROOT_DIR/opt/solvionyx-ai/solvy-tray.py" 755
  log "✓ System tray copied (line endings fixed)"
else
  log "✗ WARNING: solvy-tray.py not found"
fi

# Phase 2 - Hotkey setup script
if [ -f "$REPO_ROOT/solviony-ai/setup-hotkey.sh" ]; then
  copy_unix_file "$REPO_ROOT/solviony-ai/setup-hotkey.sh" "$CHROOT_DIR/opt/solvionyx-ai/setup-hotkey.sh" 755
  log "✓ Hotkey setup script copied (line endings fixed)"
else
  log "✗ WARNING: setup-hotkey.sh not found"
fi

# Configuration file
if [ -f "$REPO_ROOT/solviony-ai/ai.env" ]; then
  copy_unix_file "$REPO_ROOT/solviony-ai/ai.env" "$CHROOT_DIR/etc/solvionyx/ai.env" 600
  log "✓ AI config copied (line endings fixed)"
else
  log "✗ WARNING: ai.env not found"
fi

# Install systemd service
if [ -f "$REPO_ROOT/solviony-ai/solvionyx-ai.service" ]; then
  copy_unix_file "$REPO_ROOT/solviony-ai/solvionyx-ai.service" "$CHROOT_DIR/etc/systemd/system/solvionyx-ai.service" 644
  log "✓ Systemd service installed (line endings fixed)"
else
  log "✗ WARNING: solvionyx-ai.service not found"
fi

# Install desktop launchers
sudo install -d "$CHROOT_DIR/usr/share/applications"
if [ -f "$REPO_ROOT/solviony-ai/solvionyx-ai.desktop" ]; then
  copy_unix_file "$REPO_ROOT/solviony-ai/solvionyx-ai.desktop" "$CHROOT_DIR/usr/share/applications/solvionyx-ai.desktop" 644
  log "✓ Desktop launcher installed (line endings fixed)"
else
  log "✗ WARNING: solvionyx-ai.desktop not found"
fi

# Phase 2 - Tray autostart
sudo install -d "$CHROOT_DIR/etc/xdg/autostart"
if [ -f "$REPO_ROOT/solviony-ai/solvy-tray.desktop" ]; then
  copy_unix_file "$REPO_ROOT/solviony-ai/solvy-tray.desktop" "$CHROOT_DIR/etc/xdg/autostart/solvy-tray.desktop" 644
  log "✓ Tray autostart installed (line endings fixed)"
else
  log "✗ WARNING: solvy-tray.desktop not found"
fi

# Enable service
log "Enabling AI service..."
sudo chroot "$CHROOT_DIR" /bin/bash -c "systemctl enable solvionyx-ai.service 2>&1 || true"

log "Solvionyx AI Assistant (Solvy) installation complete"
log "Phase 2 features: CLI tool, quick dialog, system tray, notifications"
# ===== PHASE 3 END =====

###############################################################################
# WELCOME APP (first-boot welcome screen)
###############################################################################
log "Installing Solvionyx Welcome App"

sudo install -d "$CHROOT_DIR/usr/share/solvionyx-welcome"
sudo install -d "$CHROOT_DIR/usr/share/solvionyx-welcome/ui"
sudo install -d "$CHROOT_DIR/etc/xdg/autostart"

# Main welcome script
if [ -f "$WELCOME_SRC/solvionyx-welcome.py" ]; then
  copy_unix_file "$WELCOME_SRC/solvionyx-welcome.py" \
    "$CHROOT_DIR/usr/share/solvionyx-welcome/solvionyx-welcome.py" 755
  log "✓ Welcome app installed"
else
  log "✗ WARNING: solvionyx-welcome.py not found at $WELCOME_SRC"
fi

# First-boot helper script
if [ -f "$WELCOME_SRC/solvionyx-firstboot.sh" ]; then
  copy_unix_file "$WELCOME_SRC/solvionyx-firstboot.sh" \
    "$CHROOT_DIR/usr/share/solvionyx-welcome/solvionyx-firstboot.sh" 755
fi

# UI assets
if [ -d "$WELCOME_SRC/ui" ]; then
  sudo cp -r "$WELCOME_SRC/ui/." "$CHROOT_DIR/usr/share/solvionyx-welcome/ui/" 2>/dev/null || true
  log "✓ Welcome UI assets installed"
fi

# Desktop launcher — install into applications (for manual launch)
if [ -f "$WELCOME_SRC/solvionyx-welcome.desktop" ]; then
  copy_unix_file "$WELCOME_SRC/solvionyx-welcome.desktop" \
    "$CHROOT_DIR/usr/share/applications/solvionyx-welcome.desktop" 644
fi

# Autostart entry — runs on first login after install (skipped in installer mode)
sudo tee "$CHROOT_DIR/etc/xdg/autostart/solvionyx-welcome.desktop" >/dev/null <<'WEOF'
[Desktop Entry]
Type=Application
Name=Solvionyx Welcome
Exec=/bin/sh -c 'grep -q "solvionyx-installer.target" /proc/cmdline 2>/dev/null || exec /usr/bin/python3 /usr/share/solvionyx-welcome/solvionyx-welcome.py'
Icon=solvionyx
Comment=Welcome to Solvionyx OS
X-GNOME-Autostart-enabled=true
X-GNOME-Autostart-Delay=3
OnlyShowIn=GNOME;
WEOF

log "Welcome app installation complete"

###############################################################################
# PLYMOUTH — SOLVIONYX (OEM-grade, persistent, boot-safe)
###############################################################################
log "Configuring Plymouth (Solvionyx OEM splash)"

# Theme directory
sudo install -d "$CHROOT_DIR/usr/share/plymouth/themes/solvionyx"

# Install theme assets (flat layout under themes/solvionyx/)
if [ -d "$BRANDING_SRC/plymouth/solvionyx" ]; then
  sudo cp -a "$BRANDING_SRC/plymouth/solvionyx/." \
    "$CHROOT_DIR/usr/share/plymouth/themes/solvionyx/" 2>/dev/null || true
fi
if [ -f "$BRANDING_SRC/plymouth/solvionyx.script" ]; then
  sudo install -m 0644 "$BRANDING_SRC/plymouth/solvionyx.script" \
    "$CHROOT_DIR/usr/share/plymouth/themes/solvionyx/solvionyx.script"
elif [ -f "$BRANDING_SRC/plymouth/solvionyx/solvionyx.script" ]; then
  sudo install -m 0644 "$BRANDING_SRC/plymouth/solvionyx/solvionyx.script" \
    "$CHROOT_DIR/usr/share/plymouth/themes/solvionyx/solvionyx.script"
fi
if [ -f "$SOLVIONYX_BOOT_LOGO" ]; then
  sudo install -m 0644 "$SOLVIONYX_BOOT_LOGO" \
    "$CHROOT_DIR/usr/share/plymouth/themes/solvionyx/logo.png"
fi

sudo tee "$CHROOT_DIR/usr/share/plymouth/themes/solvionyx/solvionyx.plymouth" >/dev/null <<'EOF'
[Plymouth Theme]
Name=Solvionyx
Description=Solvionyx OS Aurora Boot
ModuleName=script

[script]
ImageDir=/usr/share/plymouth/themes/solvionyx
ScriptFile=/usr/share/plymouth/themes/solvionyx/solvionyx.script
EOF

###############################################################################
# Plymouth daemon config — KEEP SPLASH ALIVE
###############################################################################
sudo install -d "$CHROOT_DIR/etc/plymouth"
sudo tee "$CHROOT_DIR/etc/plymouth/plymouthd.conf" >/dev/null <<'EOF'
[Daemon]
Theme=solvionyx
ShowDelay=0
DeviceTimeout=30
EOF

###############################################################################
# Activate Plymouth (inside chroot)
###############################################################################
chroot_sh <<'EOF'
set -e

# Register and force Solvionyx theme
update-alternatives --install \
  /usr/share/plymouth/themes/default.plymouth default.plymouth \
  /usr/share/plymouth/themes/solvionyx/solvionyx.plymouth 200 || true

update-alternatives --set default.plymouth \
  /usr/share/plymouth/themes/solvionyx/solvionyx.plymouth || true

# Ensure plymouth hooks are embedded (already generated earlier; best-effort update)
update-initramfs -u || true

EOF

###############################################################################
# DISABLE GRUB OS-PROBER + ZZ-UPDATE-GRUB KERNEL HOOK IN SQUASHFS
# These scripts scan mounted devices (including the live CD-ROM) and inject
# /.disk/info references into grub.cfg, causing GRUB to fail on the installed system.
###############################################################################
log "Disabling 30_os-prober and zz-update-grub in squashfs"
# Disable 30_os-prober in grub.d
if [ -f "$CHROOT_DIR/etc/grub.d/30_os-prober" ]; then
  sudo chmod -x "$CHROOT_DIR/etc/grub.d/30_os-prober"
  log "  ✓ Disabled /etc/grub.d/30_os-prober"
fi
# Disable 05_debian_theme in grub.d
if [ -f "$CHROOT_DIR/etc/grub.d/05_debian_theme" ]; then
  sudo chmod -x "$CHROOT_DIR/etc/grub.d/05_debian_theme"
  log "  ✓ Disabled /etc/grub.d/05_debian_theme"
fi
# Null out zz-update-grub kernel hook — prevents update-initramfs from triggering update-grub
if [ -f "$CHROOT_DIR/etc/kernel/postinst.d/zz-update-grub" ]; then
  sudo tee "$CHROOT_DIR/etc/kernel/postinst.d/zz-update-grub" >/dev/null <<'HOOKEOF'
#!/bin/sh
# Disabled by Solvionyx build — grub.cfg is written by install-grub.sh at install time
exit 0
HOOKEOF
  log "  ✓ Nulled out /etc/kernel/postinst.d/zz-update-grub"
fi
if [ -f "$CHROOT_DIR/etc/kernel/postrm.d/zz-update-grub" ]; then
  sudo tee "$CHROOT_DIR/etc/kernel/postrm.d/zz-update-grub" >/dev/null <<'HOOKEOF'
#!/bin/sh
# Disabled by Solvionyx build — grub.cfg is written by install-grub.sh at install time
exit 0
HOOKEOF
  log "  ✓ Nulled out /etc/kernel/postrm.d/zz-update-grub"
fi

###############################################################################
# REMOVE DEBIAN BRANDING (watermark, fallback assets)
###############################################################################
log "Removing Debian branding and enforcing Solvionyx identity"
# Remove Debian-specific logo/pixmap files
sudo rm -f "$CHROOT_DIR/usr/share/plymouth/themes/text/debian-logo.png" || true
sudo rm -f "$CHROOT_DIR/usr/share/pixmaps/debian-logo.png" || true
sudo rm -f "$CHROOT_DIR/usr/share/pixmaps/debian.png" || true
sudo rm -f "$CHROOT_DIR/usr/share/gnome-control-center/pixmaps/debian-logo.png" || true
# Remove desktop-base GDM/GNOME Shell theme that shows "debian 12" banner
sudo rm -f "$CHROOT_DIR/usr/share/gnome-shell/theme/gdm3.css" || true
sudo rm -rf "$CHROOT_DIR/usr/share/desktop-base" || true
# Remove AccountsService default face (debian swirl avatar on GDM login)
sudo rm -f "$CHROOT_DIR/var/lib/AccountsService/icons/liveuser" || true
# Copy Solvionyx logo as the default GDM face icon fallback
sudo install -d "$CHROOT_DIR/usr/share/pixmaps"
sudo install -m 0644 "$SOLVIONYX_LOGO" "$CHROOT_DIR/usr/share/pixmaps/gnome-logo-icon.png" 2>/dev/null || true
# Set as GDM default user avatar
sudo install -d "$CHROOT_DIR/var/lib/AccountsService/icons"
sudo install -m 0644 "$SOLVIONYX_LOGO" "$CHROOT_DIR/var/lib/AccountsService/icons/default" 2>/dev/null || true

# Scrub remaining Debian-named logo files (Solvionyx replaces; do not ship debian-logo paths)
chroot_sh <<'EOF'
set -e
find /usr/share/pixmaps -maxdepth 1 -type f \( -iname '*debian*' \) -delete 2>/dev/null || true
find /usr/share/icons/hicolor -type f \( -iname '*debian*' \) -path '*/apps/*' -delete 2>/dev/null || true
find /usr/share/icons/hicolor -type f \( -iname '*debian*' \) -path '*/emblems/*' -delete 2>/dev/null || true
# Remove Debian vendor splash assets (GDM can show "debian 12" from here)
if [ -d /usr/share/images/vendor-logos ]; then
  find /usr/share/images/vendor-logos -type f \( -iname '*debian*' -o -iname '*swirl*' \) -delete 2>/dev/null || true
fi
# Best-effort purge desktop-base (optional meta-package; removes Debian greeter theme)
DEBIAN_FRONTEND=noninteractive apt-get purge -y desktop-base 2>/dev/null || true
rm -rf /usr/share/desktop-base 2>/dev/null || true
# Remove Debian-branded Plymouth only (keep "details" — initramfs hook requires it)
for t in debian debian-theme; do
  rm -rf "/usr/share/plymouth/themes/${t}" 2>/dev/null || true
done
rm -f /usr/share/plymouth/themes/text/debian-logo.png 2>/dev/null || true
if [ ! -d /usr/share/plymouth/themes/details ]; then
  apt-get update -qq 2>/dev/null || true
  DEBIAN_FRONTEND=noninteractive apt-get install -y --reinstall plymouth-themes 2>/dev/null || true
  rm -rf /usr/share/plymouth/themes/debian /usr/share/plymouth/themes/debian-theme 2>/dev/null || true
fi
if [ -f /etc/plymouth/plymouthd.conf ]; then
  sed -i 's/^Theme=.*/Theme=solvionyx/' /etc/plymouth/plymouthd.conf
fi
update-alternatives --set default.plymouth \
  /usr/share/plymouth/themes/solvionyx/solvionyx.plymouth 2>/dev/null || true
EOF

log "Refreshing initramfs after Plymouth/Debian branding lock-in"
chroot_sh <<'EOF'
set -e
_run_initramfs() {
  if [ -x /usr/sbin/update-initramfs.distrib ]; then
    /usr/sbin/update-initramfs.distrib "$@"
  elif [ -x /usr/sbin/update-initramfs ] && [ ! -L /usr/sbin/update-initramfs ]; then
    /usr/sbin/update-initramfs "$@"
  else
    return 1
  fi
}
for v in /boot/vmlinuz-*; do
  [ -f "$v" ] || continue
  kver="${v#/boot/vmlinuz-}"
  rm -f "/boot/initrd.img-${kver}" 2>/dev/null || true
  _run_initramfs -c -k "$kver" || _run_initramfs -u -k "$kver" || true
done
EOF

###############################################################################
# VIRTUALBOX GRAPHICS — Load vboxvideo in both live session and installed system
# vboxvideo must be enumerated before mutter/gdm initialises DRM.
# Adding to /etc/modules guarantees systemd-modules-load picks it up.
###############################################################################
log "Configuring VirtualBox graphics module (vboxvideo)"
chroot_sh <<'EOF'
set -e
# Add vboxvideo to /etc/modules if not already present
grep -qxF 'vboxvideo' /etc/modules 2>/dev/null || echo 'vboxvideo' >> /etc/modules

# Create a modprobe softdep so vboxvideo loads before DRM subsystem finalises
mkdir -p /etc/modprobe.d
cat > /etc/modprobe.d/solvionyx-vbox.conf <<'MOD'
# VirtualBox VMSVGA / VBoxVGA driver — must load before GNOME initialises
softdep drm pre: vboxvideo
options vboxvideo modeset=1
MOD
EOF
log "✓ vboxvideo module configuration written"

###############################################################################
# FORCE SYSTEM LOGO (LSB + GNOME + Plymouth fallback)
###############################################################################
chroot_sh <<'EOF'
set -e
mkdir -p /usr/share/pixmaps
cp /usr/share/pixmaps/solvionyx.png /usr/share/pixmaps/distributor-logo.png || true

mkdir -p /usr/share/gnome-control-center/pixmaps
cp /usr/share/pixmaps/solvionyx.png \
   /usr/share/gnome-control-center/pixmaps/distributor-logo.png || true
EOF

###############################################################################
# AUDIO BRANDING (single, non-duplicated)
###############################################################################
log "Installing Solvionyx audio branding (if present)"
AUDIO_SRC="$BRANDING_SRC/audio"
if [ -d "$AUDIO_SRC" ]; then
  sudo install -d "$CHROOT_DIR/usr/share/solvionyx/audio"
  sudo cp -a "$AUDIO_SRC/." "$CHROOT_DIR/usr/share/solvionyx/audio/" || true
  sudo find "$CHROOT_DIR/usr/share/solvionyx/audio" -type f -exec chmod 0644 {} \; || true
fi

if [ "$EDITION" = "gnome" ]; then
  sudo install -d "$CHROOT_DIR/usr/bin"
  sudo tee "$CHROOT_DIR/usr/bin/solvionyx-login-sound" >/dev/null <<'EOF'
#!/bin/sh
SOUND="/usr/share/solvionyx/audio/boot/boot-chime.mp3"
[ -f "$SOUND" ] || SOUND="/usr/share/solvionyx/audio/boot/solvionyx-boot-startup.mp3"
[ -f "$SOUND" ] || exit 0

FLAG="/run/user/$(id -u)/.solvionyx-login-sound-played"
[ -f "$FLAG" ] && exit 0

if command -v pw-play >/dev/null 2>&1; then
  pw-play "$SOUND" >/dev/null 2>&1 &
elif command -v paplay >/dev/null 2>&1; then
  paplay "$SOUND" >/dev/null 2>&1 &
fi

touch "$FLAG"
EOF
  sudo chmod +x "$CHROOT_DIR/usr/bin/solvionyx-login-sound"

  sudo install -d "$CHROOT_DIR/etc/xdg/autostart"
  sudo tee "$CHROOT_DIR/etc/xdg/autostart/solvionyx-login-sound.desktop" >/dev/null <<'EOF'
[Desktop Entry]
Type=Application
Name=Solvionyx Login Sound
Exec=/bin/sh -c 'grep -q "solvionyx-installer.target" /proc/cmdline 2>/dev/null || exec /usr/bin/solvionyx-login-sound'
OnlyShowIn=GNOME;
X-GNOME-Autostart-enabled=true
NoDisplay=true
EOF
fi

###############################################################################
# CALAMARES — OFFICIAL BRANDING + SLIDESHOW + POST-INSTALL CLEANUP
###############################################################################
log "Configuring Calamares (branding + slideshow + post-install cleanup)"
sudo install -d "$CHROOT_DIR/usr/share/calamares"
sudo install -d "$CHROOT_DIR/usr/share/calamares/branding"
sudo install -d "$CHROOT_DIR/usr/share/calamares/slideshow"
if [ -d "$CALAMARES_SRC" ]; then
  sudo cp -a "$CALAMARES_SRC/." "$CHROOT_DIR/usr/share/calamares/" || true
fi

###############################################################################
# CALAMARES SETTINGS — Use repository configuration
###############################################################################
log "Configuring Calamares with repository settings"
sudo install -d "$CHROOT_DIR/etc/calamares"
sudo install -d "$CHROOT_DIR/etc/calamares/modules"

# Copy module configurations from branding/calamares/modules first
if [ -d "$CHROOT_DIR/usr/share/calamares/modules" ]; then
  sudo cp -a "$CHROOT_DIR/usr/share/calamares/modules/." "$CHROOT_DIR/etc/calamares/modules/" || true
  log "  Copied module configs from branding"
fi

# Copy additional module configurations from repository root
log "Copying additional Calamares module configurations from repository root"
for conf in partition.conf bootloader.conf keyboard.conf locale.conf users.conf \
            unpackfs.conf welcome.conf finished.conf displaymanager.conf; do
  if [ -f "$REPO_ROOT/$conf" ]; then
    sudo cp "$REPO_ROOT/$conf" "$CHROOT_DIR/etc/calamares/modules/$conf"
    log "  Copied $conf"
  fi
done

# Copy all custom shellprocess and module configs from branding/calamares/modules/
log "Copying custom Calamares module configs from branding/calamares/modules/"
if [ -d "$CALAMARES_SRC/modules" ]; then
  find "$CALAMARES_SRC/modules" -maxdepth 1 -name "*.conf" | while read -r conf_file; do
    conf_name="$(basename "$conf_file")"
    sudo cp "$conf_file" "$CHROOT_DIR/etc/calamares/modules/$conf_name"
    log "  Copied $conf_name"
  done
fi

# Install Calamares installer scripts to /usr/lib/solvionyx/installer/
log "Installing Calamares installer scripts"
sudo install -d "$CHROOT_DIR/usr/lib/solvionyx/installer"
if [ -d "$CALAMARES_SRC/scripts" ]; then
  find "$CALAMARES_SRC/scripts" -name "*.sh" | while read -r script_file; do
    sudo install -m 0755 "$script_file" "$CHROOT_DIR/usr/lib/solvionyx/installer/"
    log "  Installed $(basename "$script_file")"
  done
fi

# Copy and RENAME network.conf → networkcfg.conf
if [ -f "$REPO_ROOT/network.conf" ]; then
  sudo cp "$REPO_ROOT/network.conf" "$CHROOT_DIR/etc/calamares/modules/networkcfg.conf"
  log "  Copied network.conf as networkcfg.conf"
fi

# Copy and RENAME services.conf → services-systemd.conf
if [ -f "$REPO_ROOT/services.conf" ]; then
  sudo cp "$REPO_ROOT/services.conf" "$CHROOT_DIR/etc/calamares/modules/services-systemd.conf"
  log "  Copied services.conf as services-systemd.conf"
fi

# Copy settings.conf from repository (contains correct shellprocess sequence)
if [ -f "$CALAMARES_SRC/settings.conf" ]; then
  sudo cp "$CALAMARES_SRC/settings.conf" "$CHROOT_DIR/etc/calamares/settings.conf"
  log "  Copied settings.conf from repository"
else
  log "  WARNING: settings.conf not found in repository, using fallback"
fi

# Ensure Calamares branding logo exists (best-effort)
sudo install -d "$CHROOT_DIR/usr/share/calamares/branding/solvionyx"
sudo install -d "$CHROOT_DIR/usr/share/calamares/branding/solvionyx/slideshow"
if [ -f "$SOLVIONYX_INSTALLER_LOGO" ]; then
  sudo install -m 0644 "$SOLVIONYX_INSTALLER_LOGO" \
    "$CHROOT_DIR/usr/share/calamares/branding/solvionyx/logo.png" || true
elif [ ! -f "$CHROOT_DIR/usr/share/calamares/branding/solvionyx/logo.png" ]; then
  sudo install -m 0644 "$SOLVIONYX_LOGO" "$CHROOT_DIR/usr/share/calamares/branding/solvionyx/logo.png" || true
fi
if [ ! -f "$CHROOT_DIR/usr/share/calamares/branding/solvionyx/product.png" ]; then
  sudo install -m 0644 "$SOLVIONYX_LOGO" \
    "$CHROOT_DIR/usr/share/calamares/branding/solvionyx/product.png" 2>/dev/null || true
fi

# Only create fallback branding.desc if your repo didn't provide one
if [ ! -f "$CHROOT_DIR/usr/share/calamares/branding/solvionyx/branding.desc" ]; then
  log "WARNING: Missing Calamares branding.desc in repo copy; creating minimal fallback."
  
  # Create minimal show.qml first
  sudo tee "$CHROOT_DIR/usr/share/calamares/branding/solvionyx/show.qml" >/dev/null <<'EOF'
import QtQuick 2.0;
import calamares.slideshow 1.0;

Presentation {
    id: presentation

    function onActivate() {
        presentation.currentSlide = 0;
    }

    function onLeave() {} 

    Rectangle {
        anchors.fill: parent
        color: "#081a33"
        
        Column {
            anchors.centerIn: parent
            spacing: 20
            
            Text {
                text: "Installing Solvionyx OS Aurora"
                font.pixelSize: 32
                color: "#ffffff"
                anchors.horizontalCenter: parent.horizontalCenter
            }
            
            Text {
                text: "Please wait while the system is being installed..."
                font.pixelSize: 18
                color: "#aaaaaa"
                anchors.horizontalCenter: parent.horizontalCenter
            }
        }
    }
}
EOF

  # Now create branding.desc with slideshow key
  sudo tee "$CHROOT_DIR/usr/share/calamares/branding/solvionyx/branding.desc" >/dev/null <<'EOF'
---
componentName: solvionyx
strings:
  productName: "Solvionyx OS"
  version: "Aurora"
  shortVersion: "Aurora"
images:
  productLogo: "logo.png"
  productIcon: "logo.png"
style:
  sidebarBackground: "#081a33"
  sidebarText: "#ffffff"
  sidebarTextSelect: "#ffffff"
  sidebarBackgroundSelect: "#0a2a5a"
slideshow: "show.qml"
EOF
fi

###############################################################################
# OEM OOBE (First Boot Setup) — Create user AFTER install, on first boot
###############################################################################
if false; then
log "Installing Solvionyx OEM OOBE (first boot user creation)"

sudo install -d "$CHROOT_DIR/usr/libexec/solvionyx-oobe"
sudo install -d "$CHROOT_DIR/etc/systemd/system"
sudo install -d "$CHROOT_DIR/etc/polkit-1/rules.d"
sudo install -d "$CHROOT_DIR/usr/bin"
sudo install -d "$CHROOT_DIR/var/lib/solvionyx"

# Root helper (runs via pkexec)
sudo tee "$CHROOT_DIR/usr/libexec/solvionyx-oobe/apply-setup" >/dev/null <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

MARKER="/var/lib/solvionyx/oobe-complete"
ENABLE_MARKER="/var/lib/solvionyx/oobe-enable"
OEM_USER_FILE="/var/lib/solvionyx/oem-user"
SERVICE_NAME="solvionyx-oobe.service"

usage() {
  echo "Usage: apply-setup --username U --password P --timezone TZ --keyboard K --locale LOCALE"
  exit 2
}

USERNAME=""
PASSWORD=""
TIMEZONE="Etc/UTC"
KEYBOARD="us"
LOCALE="en_US.UTF-8"

while [ $# -gt 0 ]; do
  case "$1" in
    --username) USERNAME="${2:-}"; shift 2;;
    --password) PASSWORD="${2:-}"; shift 2;;
    --timezone) TIMEZONE="${2:-}"; shift 2;;
    --keyboard) KEYBOARD="${2:-}"; shift 2;;
    --locale)   LOCALE="${2:-}"; shift 2;;
    *) usage;;
  esac
done

[ -n "$USERNAME" ] || usage
[ -n "$PASSWORD" ] || usage

if ! echo "$USERNAME" | grep -Eq '^[a-z_][a-z0-9_-]{0,31}$'; then
  echo "Invalid username. Use lowercase letters, numbers, underscore, dash."
  exit 3
fi

[ -f "$MARKER" ] && exit 0

if id "$USERNAME" >/dev/null 2>&1; then
  echo "User already exists: $USERNAME"
  exit 4
fi

useradd -m -s /bin/bash "$USERNAME"
echo "$USERNAME:$PASSWORD" | chpasswd
usermod -aG sudo,video,audio,netdev,plugdev "$USERNAME" || true

command -v timedatectl >/dev/null 2>&1 && timedatectl set-timezone "$TIMEZONE" || true
command -v localectl   >/dev/null 2>&1 && localectl set-x11-keymap "$KEYBOARD" || true
command -v update-locale >/dev/null 2>&1 && update-locale LANG="$LOCALE" || true
command -v localectl   >/dev/null 2>&1 && localectl set-locale LANG="$LOCALE" || true

if [ -f /etc/gdm3/custom.conf ]; then
  sed -i 's/^AutomaticLoginEnable=.*/AutomaticLoginEnable=false/' /etc/gdm3/custom.conf || true
  sed -i '/^AutomaticLogin=/d' /etc/gdm3/custom.conf || true
fi

mkdir -p /var/lib/solvionyx
touch "$MARKER"

rm -f "$ENABLE_MARKER" "$OEM_USER_FILE" || true
systemctl disable "$SERVICE_NAME" >/dev/null 2>&1 || true

systemctl enable solvionyx-oobe-cleanup.service >/dev/null 2>&1 || true
systemctl reboot
EOF
sudo chmod +x "$CHROOT_DIR/usr/libexec/solvionyx-oobe/apply-setup"

# OEM enable script (run at end of installation inside target)
sudo tee "$CHROOT_DIR/usr/libexec/solvionyx-oobe/enable-oem-mode" >/dev/null <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

MARKER="/var/lib/solvionyx/oobe-complete"
ENABLE_MARKER="/var/lib/solvionyx/oobe-enable"
OEM_USER_FILE="/var/lib/solvionyx/oem-user"
SERVICE_NAME="solvionyx-oobe.service"
OEM_USER="${SOLVIONYX_OEM_USER:-solvionyx-oem}"

[ -f "$MARKER" ] && exit 0

mkdir -p /var/lib/solvionyx
echo "$OEM_USER" > "$OEM_USER_FILE"
touch "$ENABLE_MARKER"

if ! id "$OEM_USER" >/dev/null 2>&1; then
  useradd -m -s /bin/bash "$OEM_USER"
  passwd -d "$OEM_USER" >/dev/null 2>&1 || true
  usermod -aG sudo,video,audio,netdev,plugdev "$OEM_USER" || true
fi

cat > /etc/sudoers.d/90-solvionyx-oem <<EOL
$OEM_USER ALL=(ALL) NOPASSWD:ALL
EOL
chmod 0440 /etc/sudoers.d/90-solvionyx-oem

rm -f /usr/share/applications/gnome-initial-setup.desktop || true
rm -f /etc/xdg/autostart/gnome-initial-setup-first-login.desktop || true

mkdir -p /etc/gdm3
cat > /etc/gdm3/custom.conf <<EOL
[daemon]
AutomaticLoginEnable=true
AutomaticLogin=$OEM_USER
InitialSetupEnable=false
WaylandEnable=false
EOL

systemctl daemon-reload || true
systemctl enable "$SERVICE_NAME" >/dev/null 2>&1 || true
exit 0
EOF
sudo chmod +x "$CHROOT_DIR/usr/libexec/solvionyx-oobe/enable-oem-mode"

# Cleanup service + script
sudo tee "$CHROOT_DIR/etc/systemd/system/solvionyx-oobe-cleanup.service" >/dev/null <<'EOF'
[Unit]
Description=Solvionyx OOBE Cleanup (remove OEM user after setup)
After=multi-user.target

[Service]
Type=oneshot
ExecStart=/usr/libexec/solvionyx-oobe/cleanup

[Install]
WantedBy=multi-user.target
EOF

sudo tee "$CHROOT_DIR/usr/libexec/solvionyx-oobe/cleanup" >/dev/null <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

MARKER="/var/lib/solvionyx/oobe-complete"
OEM_USER_FILE="/var/lib/solvionyx/oem-user"
OEM_USER="${SOLVIONYX_OEM_USER:-}"

[ -f "$MARKER" ] || exit 0

rm -f /etc/sudoers.d/90-solvionyx-oem || true
rm -f /var/lib/solvionyx/oobe-enable || true

if [ -z "$OEM_USER" ] && [ -f "$OEM_USER_FILE" ]; then
  OEM_USER="$(cat "$OEM_USER_FILE" 2>/dev/null || true)"
fi
[ -n "$OEM_USER" ] || OEM_USER="solvionyx-oem"

rm -f "$OEM_USER_FILE" || true

if id "$OEM_USER" >/dev/null 2>&1; then
  pkill -u "$OEM_USER" >/dev/null 2>&1 || true
  userdel -r "$OEM_USER" >/dev/null 2>&1 || true
fi

systemctl disable solvionyx-oobe-cleanup.service >/dev/null 2>&1 || true
exit 0
EOF
sudo chmod +x "$CHROOT_DIR/usr/libexec/solvionyx-oobe/cleanup"

# Polkit rule
sudo tee "$CHROOT_DIR/etc/polkit-1/rules.d/49-solvionyx-oobe.rules" >/dev/null <<'EOF'
polkit.addRule(function(action, subject) {
  if (action.id == "org.freedesktop.policykit.exec" &&
      subject.isActive && subject.local) {
    var cmd = action.lookup("command_line");
    if (cmd && cmd.indexOf("/usr/libexec/solvionyx-oobe/apply-setup") !== -1) {
      if (subject.user && subject.user.indexOf("solvionyx") === 0) {
        return polkit.Result.YES;
      }
    }
  }
});
EOF

# OOBE wizard
sudo tee "$CHROOT_DIR/usr/bin/solvionyx-oobe" >/dev/null <<'EOF'
#!/usr/bin/env python3
import os, sys, subprocess
from PyQt5 import QtWidgets

MARKER = "/var/lib/solvionyx/oobe-complete"

class OOBE(QtWidgets.QWizard):
    def __init__(self):
        super().__init__()
        self.setWindowTitle("Welcome to Solvionyx OS")
        self.setWizardStyle(QtWidgets.QWizard.ModernStyle)

        p1 = QtWidgets.QWizardPage()
        p1.setTitle("Welcome to Solvionyx OS Aurora")
        l1 = QtWidgets.QVBoxLayout()
        l1.addWidget(QtWidgets.QLabel(
            "Let’s finish setting up your device.\n\n"
            "You will create your user account and choose regional settings."
        ))
        p1.setLayout(l1)
        self.addPage(p1)

        p2 = QtWidgets.QWizardPage()
        p2.setTitle("Region & Input")
        self.locale = QtWidgets.QLineEdit("en_US.UTF-8")
        tz_default = "Etc/UTC"
        try:
            if os.path.exists("/etc/timezone"):
                with open("/etc/timezone", "r", encoding="utf-8") as f:
                    t = f.read().strip()
                    if t:
                        tz_default = t
        except Exception:
            pass
        self.timezone = QtWidgets.QLineEdit(tz_default)
        self.keyboard = QtWidgets.QLineEdit("us")

        form = QtWidgets.QFormLayout()
        form.addRow("Language / Locale (optional):", self.locale)
        form.addRow("Timezone:", self.timezone)
        form.addRow("Keyboard Layout:", self.keyboard)

        hint = QtWidgets.QLabel(
            "Examples:\n"
            "  Locale: en_US.UTF-8, en_GB.UTF-8, fr_FR.UTF-8\n"
            "  Timezone: America/Chicago, America/New_York, Europe/London\n"
            "  Keyboard: us, gb, fr, de"
        )
        hint.setWordWrap(True)

        v2 = QtWidgets.QVBoxLayout()
        v2.addLayout(form)
        v2.addWidget(hint)
        p2.setLayout(v2)
        self.addPage(p2)

        p3 = QtWidgets.QWizardPage()
        p3.setTitle("Create Your Account")
        self.username = QtWidgets.QLineEdit()
        self.password = QtWidgets.QLineEdit()
        self.password.setEchoMode(QtWidgets.QLineEdit.Password)
        self.password2 = QtWidgets.QLineEdit()
        self.password2.setEchoMode(QtWidgets.QLineEdit.Password)

        form3 = QtWidgets.QFormLayout()
        form3.addRow("Username:", self.username)
        form3.addRow("Password:", self.password)
        form3.addRow("Confirm Password:", self.password2)

        note = QtWidgets.QLabel("Username should be lowercase (e.g., mauri).")
        note.setWordWrap(True)

        v3 = QtWidgets.QVBoxLayout()
        v3.addLayout(form3)
        v3.addWidget(note)
        p3.setLayout(v3)
        self.addPage(p3)

        p4 = QtWidgets.QWizardPage()
        p4.setTitle("Ready to Apply")
        self.summary = QtWidgets.QLabel("")
        self.summary.setWordWrap(True)
        v4 = QtWidgets.QVBoxLayout()
        v4.addWidget(self.summary)
        p4.setLayout(v4)
        self.addPage(p4)

        self.currentIdChanged.connect(self.on_page_changed)

    def on_page_changed(self, idx):
        if idx == 3:
            self.summary.setText(
                "Click Finish to create your account and apply settings.\n\n"
                f"Username: {self.username.text().strip()}\n"
                f"Timezone: {self.timezone.text().strip()}\n"
                f"Keyboard: {self.keyboard.text().strip()}\n"
                f"Locale: {self.locale.text().strip()}\n"
            )

    def validateCurrentPage(self):
        if self.currentId() == 2:
            u = self.username.text().strip()
            p1 = self.password.text()
            p2 = self.password2.text()
            if not u:
                QtWidgets.QMessageBox.critical(self, "Error", "Username is required.")
                return False
            if p1 != p2 or not p1:
                QtWidgets.QMessageBox.critical(self, "Error", "Passwords do not match (or are empty).")
                return False
        return True

    def accept(self):
        if os.path.exists(MARKER):
            QtWidgets.QMessageBox.information(self, "Setup Complete", "Setup is already complete.")
            sys.exit(0)

        u = self.username.text().strip()
        pw = self.password.text()
        tz = self.timezone.text().strip() or "Etc/UTC"
        kb = self.keyboard.text().strip() or "us"
        loc = self.locale.text().strip() or "en_US.UTF-8"

        cmd = [
            "pkexec",
            "/usr/libexec/solvionyx-oobe/apply-setup",
            "--username", u,
            "--password", pw,
            "--timezone", tz,
            "--keyboard", kb,
            "--locale", loc,
        ]

        try:
            subprocess.check_call(cmd)
        except subprocess.CalledProcessError as e:
            QtWidgets.QMessageBox.critical(self, "Setup Failed", f"Failed to apply setup.\n\n{e}")
            return

        super().accept()

def main():
    if os.path.exists(MARKER):
        return 0
    app = QtWidgets.QApplication(sys.argv)
    w = OOBE()
    w.show()
    return app.exec_()

if __name__ == "__main__":
    raise SystemExit(main())
EOF
sudo chmod +x "$CHROOT_DIR/usr/bin/solvionyx-oobe"

# OOBE launcher + unit
sudo tee "$CHROOT_DIR/usr/libexec/solvionyx-oobe/launch-oobe" >/dev/null <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

MARKER="/var/lib/solvionyx/oobe-complete"
ENABLE_MARKER="/var/lib/solvionyx/oobe-enable"
OEM_USER_FILE="/var/lib/solvionyx/oem-user"

[ -f "$MARKER" ] && exit 0
[ -f "$ENABLE_MARKER" ] || exit 0

OEM_USER="solvionyx-oem"
[ -f "$OEM_USER_FILE" ] && OEM_USER="$(cat "$OEM_USER_FILE" 2>/dev/null || true)"
[ -n "$OEM_USER" ] || OEM_USER="solvionyx-oem"

UID_NUM="$(id -u "$OEM_USER" 2>/dev/null || true)"
[ -n "${UID_NUM:-}" ] || exit 0

for _ in $(seq 1 120); do
  [ -d "/run/user/$UID_NUM" ] && break
  sleep 1
done
[ -d "/run/user/$UID_NUM" ] || exit 0

DISPLAY_ENV=":0"
[ -n "${DISPLAY:-}" ] && DISPLAY_ENV="$DISPLAY"

runuser -l "$OEM_USER" -c "env DISPLAY=$DISPLAY_ENV XDG_RUNTIME_DIR=/run/user/$UID_NUM /usr/bin/solvionyx-oobe" >/dev/null 2>&1 || true
exit 0
EOF
sudo chmod +x "$CHROOT_DIR/usr/libexec/solvionyx-oobe/launch-oobe"

sudo tee "$CHROOT_DIR/etc/systemd/system/solvionyx-oobe.service" >/dev/null <<'EOF'
[Unit]
Description=Solvionyx OEM First Boot Wizard
ConditionPathExists=/var/lib/solvionyx/oobe-enable
After=graphical.target

[Service]
Type=oneshot
ExecStart=/usr/libexec/solvionyx-oobe/launch-oobe
RemainAfterExit=yes

[Install]
WantedBy=graphical.target
EOF
fi

###############################################################################
# Standard Calamares module configurations
###############################################################################
# Note: User creation is handled by the Calamares users module during installation.

# Standard Calamares modules that need config files
sudo tee "$CHROOT_DIR/etc/calamares/modules/mount.conf" >/dev/null <<'EOF'
---
extraMounts:
  - device: proc
    fs: proc
    mountPoint: /proc
  - device: sys
    fs: sysfs
    mountPoint: /sys
  - device: /dev
    mountPoint: /dev
    options: bind
  - device: tmpfs
    fs: tmpfs
    mountPoint: /run
  - device: /run/udev
    mountPoint: /run/udev
    options: bind
btrfsSubvolumes: []
partitions: []
EOF

sudo tee "$CHROOT_DIR/etc/calamares/modules/umount.conf" >/dev/null <<'EOF'
---
srcLog: /root/.cache/calamares/session.log
destLog: /var/log/calamares.log
EOF

sudo tee "$CHROOT_DIR/etc/calamares/modules/machineid.conf" >/dev/null <<'EOF'
---
systemd: true
dbus: true
symlink: true
EOF

sudo tee "$CHROOT_DIR/etc/calamares/modules/fstab.conf" >/dev/null <<'EOF'
---
mountOptions:
  default: defaults,noatime
  btrfs: defaults,noatime,compress=zstd
  ext4: defaults,noatime
crypttabOptions: luks
efiMountOptions: umask=0077
ssdExtraMountOptions:
  ext4: discard
  jfs: discard
  xfs: discard
  btrfs: discard,ssd
  f2fs: discard
EOF

sudo tee "$CHROOT_DIR/etc/calamares/modules/localecfg.conf" >/dev/null <<'EOF'
---
geoip:
  style: none
localeGenPath: /etc/locale.gen
EOF

sudo tee "$CHROOT_DIR/etc/calamares/modules/hwclock.conf" >/dev/null <<'EOF'
---
utc: true
EOF

sudo tee "$CHROOT_DIR/etc/calamares/modules/initramfs.conf" >/dev/null <<'EOF'
---
kernel: all
EOF

sudo tee "$CHROOT_DIR/etc/calamares/modules/grubcfg.conf" >/dev/null <<'EOF'
---
overwrite: false
defaults:
  GRUB_TIMEOUT: 5
  GRUB_DEFAULT: "saved"
  GRUB_CMDLINE_LINUX_DEFAULT: "quiet splash"
  GRUB_TERMINAL: "console"
  GRUB_DISABLE_SUBMENU: "y"
  GRUB_DISABLE_RECOVERY: "false"
EOF

sudo tee "$CHROOT_DIR/etc/calamares/modules/networkcfg.conf" >/dev/null <<'EOF'
---
backend: networkmanager
EOF

###############################################################################
# LIVE SESSION — Debian live-boot authoritative autologin (GNOME SAFE)
###############################################################################
if [ "$EDITION" = "gnome" ]; then
  log "Configuring live user via systemd (no live-boot needed)"

  chroot_sh <<'EOF'
set -e

# Create live user config directory (for compatibility)
mkdir -p /etc/live/config.conf.d

cat > /etc/live/config.conf.d/01-user.conf <<'EOL'
LIVE_USER="liveuser"
LIVE_USERNAME="liveuser"
LIVE_USER_FULLNAME="Solvionyx Live User"
LIVE_USER_DEFAULT_GROUPS="audio cdrom video plugdev netdev sudo"
EOL

# NOTE: liveuser is created in BOTH live and installer modes
# In installer mode, liveuser is auto-logged in and Calamares launches via autostart
# After installation, liveuser is removed by Calamares post-install hook

# STEP 2 — Installer mode using GDM + autostart (proper X server handling)

# Create installer target that REQUIRES graphical (allows GDM to start)
cat > /etc/systemd/system/solvionyx-installer.target <<'EOL'
[Unit]
Description=Solvionyx Installer Mode
Requires=graphical.target
After=graphical.target
EOL

# CRITICAL: Configure GDM autologin at boot based on boot mode
cat > /usr/local/bin/solvionyx-gdm-config <<'EOL'
#!/bin/bash
# Configure GDM for Solvionyx.
# In LIVE mode:  enable autologin as liveuser + force Xorg
# In INSTALLED mode: force Xorg only — do NOT override autologin
#   (Calamares displaymanager module sets the real user's autologin)
# Do NOT use set -e — this script must never fail the service.

mkdir -p /etc/gdm3 2>/dev/null || true

# Detect live mode: live systems have /run/live or boot=live in cmdline
IS_LIVE=0
if [ -d /run/live ] || grep -q "boot=live" /proc/cmdline 2>/dev/null; then
  IS_LIVE=1
fi

if [ "$IS_LIVE" = "1" ]; then
  # Live session — write full autologin config
  cat > /etc/gdm3/custom.conf <<'GDMCONF' || true
[daemon]
AutomaticLoginEnable=true
AutomaticLogin=liveuser
InitialSetupEnable=false
WaylandEnable=false

[security]

[xdmcp]

[chooser]

[greeter]
LogoFile=/usr/share/pixmaps/solvionyx.png

[debug]
GDMCONF
else
  # Installed system — detect the real installed user
  INSTALLED_USER="$(ls /home 2>/dev/null | grep -v '^liveuser$' | head -n1)"
  if [ -z "$INSTALLED_USER" ]; then
    INSTALLED_USER="$(awk -F: '$3 >= 1000 && $1 != "liveuser" && $1 != "nobody" {print $1}' /etc/passwd 2>/dev/null | head -1)"
  fi

  # REWRITE custom.conf COMPLETELY on every boot.
  # GDM3's postinst runs 'ucf' which can regenerate custom.conf from its package
  # template on updates/triggers. The template has '#WaylandEnable=false' (commented
  # = Wayland ENABLED). Patching is unreliable — a full rewrite every boot is the
  # only guarantee.
  mkdir -p /etc/gdm3 2>/dev/null || true
  {
    echo '[daemon]'
    if [ -n "$INSTALLED_USER" ]; then
      echo 'AutomaticLoginEnable=true'
      echo "AutomaticLogin=$INSTALLED_USER"
    else
      echo 'AutomaticLoginEnable=false'
    fi
    echo 'InitialSetupEnable=false'
    echo 'WaylandEnable=false'
    echo ''
    echo '[security]'
    echo ''
    echo '[xdmcp]'
    echo ''
    echo '[chooser]'
    echo ''
    echo '[greeter]'
    echo 'LogoFile=/usr/share/pixmaps/solvionyx.png'
    echo ''
    echo '[debug]'
  } > /etc/gdm3/custom.conf 2>/dev/null || true

  # Pre-session cleanup — runs every boot before GDM starts.
  # Removes stale .Xauthority/.ICEauthority (created root-owned during a failed
  # Wayland session) and fixes any root-owned files in the home directory.
  if [ -n "$INSTALLED_USER" ] && [ -d "/home/$INSTALLED_USER" ]; then
    rm -f "/home/$INSTALLED_USER/.Xauthority" \
          "/home/$INSTALLED_USER/.ICEauthority" 2>/dev/null || true
    USER_UID="$(id -u "$INSTALLED_USER" 2>/dev/null)" || true
    USER_GID="$(id -g "$INSTALLED_USER" 2>/dev/null)" || true
    if [ -n "$USER_UID" ] && [ "$USER_UID" -ge 1000 ] 2>/dev/null; then
      find "/home/$INSTALLED_USER" -maxdepth 4 ! -user "$INSTALLED_USER" \
        -exec chown "${USER_UID}:${USER_GID}" {} + 2>/dev/null || true
    fi
  fi
fi

# Restart GDM if it's already running
if systemctl is-active --quiet gdm3 2>/dev/null || systemctl is-active --quiet gdm 2>/dev/null; then
  systemctl restart gdm3 2>/dev/null || systemctl restart gdm 2>/dev/null || true
fi
exit 0
EOL

chmod +x /usr/local/bin/solvionyx-gdm-config

# Service to configure GDM before it starts
cat > /etc/systemd/system/solvionyx-gdm-config.service <<'EOL'
[Unit]
Description=Configure GDM for Solvionyx (Wayland disable + session cleanup)
After=local-fs.target
Before=gdm.service gdm3.service display-manager.service

[Service]
Type=oneshot
ExecStart=/usr/local/bin/solvionyx-gdm-config
RemainAfterExit=yes
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOL

systemctl enable solvionyx-gdm-config.service || true

# XDG Autostart for Calamares (GNOME-native, installer-mode-only)
# Uses minimal conditional launcher to detect installer mode from kernel cmdline
mkdir -p /usr/local/bin
cat > /usr/local/bin/solvionyx-calamares-autostart <<'EOL'
#!/bin/bash
# Launch Calamares only in installer mode, and block other setup apps
if grep -q "systemd.unit=solvionyx-installer.target" /proc/cmdline 2>/dev/null; then
  # Disable GNOME initial setup and welcome app in installer mode
  mkdir -p "$HOME/.config"
  echo "yes" > "$HOME/.config/gnome-initial-setup-done"
  # Disable welcome app autostart for this session
  mkdir -p "$HOME/.config/autostart"
  cp /etc/xdg/autostart/solvionyx-welcome.desktop "$HOME/.config/autostart/solvionyx-welcome.desktop" 2>/dev/null || true
  grep -q 'X-GNOME-Autostart-enabled' "$HOME/.config/autostart/solvionyx-welcome.desktop" 2>/dev/null \
    && sed -i 's/X-GNOME-Autostart-enabled=.*/X-GNOME-Autostart-enabled=false/' "$HOME/.config/autostart/solvionyx-welcome.desktop" \
    || echo 'X-GNOME-Autostart-enabled=false' >> "$HOME/.config/autostart/solvionyx-welcome.desktop" 2>/dev/null || true

  # Run Calamares as root (required for mount/partition operations)
  pkexec calamares
  CALA_EXIT=$?

  # Auto-reboot after successful installation (exit 0 = user clicked Done)
  if [ $CALA_EXIT -eq 0 ]; then
    notify-send "Solvionyx OS" "Installation complete. Rebooting in 5 seconds…" \
      --icon=solvionyx --urgency=normal 2>/dev/null || true
    sleep 5
    systemctl reboot
  fi
fi
EOL

chmod +x /usr/local/bin/solvionyx-calamares-autostart

# XDG autostart desktop file (GNOME standard approach)
mkdir -p /etc/xdg/autostart
cat > /etc/xdg/autostart/solvionyx-installer.desktop <<'EOL'
[Desktop Entry]
Type=Application
Name=Solvionyx Installer
Comment=Launch Calamares Installer
Exec=/usr/local/bin/solvionyx-calamares-autostart
Icon=calamares
Terminal=false
StartupNotify=false
X-GNOME-Autostart-enabled=true
OnlyShowIn=GNOME;
EOL

chmod 644 /etc/xdg/autostart/solvionyx-installer.desktop

# PolicyKit rule to allow liveuser to run Calamares without password
mkdir -p /etc/polkit-1/rules.d
cat > /etc/polkit-1/rules.d/49-liveuser-nopasswd.rules <<'EOL'
// Allow liveuser to do everything without password (live session)
polkit.addRule(function(action, subject) {
    if (subject.user == "liveuser") {
        return polkit.Result.YES;
    }
});
EOL

# Also ensure liveuser has passwordless sudo via sudoers
mkdir -p /etc/sudoers.d
echo "liveuser ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/liveuser
chmod 440 /etc/sudoers.d/liveuser

# ============================================================
# CRITICAL FIX: Create liveuser Unix account in squashfs
# live-config is purged from the squashfs so that the installed
# system gets a clean (non-live) initramfs.  Without live-config
# there is no runtime service to create the liveuser account.
# GDM AutomaticLogin=liveuser on a non-existent user causes a
# broken PAM session → GNOME Shell crash → "Oh no!" screen.
# We therefore create the account at build time.
# ============================================================
if ! id liveuser >/dev/null 2>&1; then
  useradd -m -s /bin/bash -c "Solvionyx Live User" liveuser
  passwd -d liveuser
  # Ensure supplementary groups exist before adding liveuser to them.
  # netdev / cdrom / dip may be absent in a minimal debootstrap chroot.
  for grp in sudo audio video cdrom dip plugdev netdev; do
    getent group "$grp" >/dev/null 2>&1 || groupadd --system "$grp" 2>/dev/null || true
    usermod -aG "$grp" liveuser 2>/dev/null || true
  done
  # Pre-seed home directories so GNOME session starts cleanly
  mkdir -p /home/liveuser/.config
  mkdir -p /home/liveuser/.local/share
  mkdir -p /home/liveuser/Desktop
  chown -R liveuser:liveuser /home/liveuser
fi

# ============================================================
# CRITICAL FIX: Pre-write /etc/gdm3/custom.conf into squashfs
# solvionyx-gdm-config.service also writes this at runtime, but
# relying solely on a service creates a race risk.  Having the
# file baked into the squashfs guarantees WaylandEnable=false
# and InitialSetupEnable=false even if the service is delayed
# or fails, preventing GNOME Wayland on VirtualBox vmwgfx which
# is the direct trigger for the "Oh no!" GNOME Shell crash.
# ============================================================
mkdir -p /etc/gdm3
cat > /etc/gdm3/custom.conf <<'GDMCONF'
[daemon]
AutomaticLoginEnable=true
AutomaticLogin=liveuser
InitialSetupEnable=false
WaylandEnable=false

[security]

[xdmcp]

[chooser]

[greeter]
LogoFile=/usr/share/pixmaps/solvionyx.png

[debug]
GDMCONF

# STEP 3 — GDM handles desktop initialization in installer mode

# Branding consistency
install -d /usr/share/pixmaps
cp /usr/share/pixmaps/solvionyx.png /usr/share/pixmaps/distributor-logo.png || true

# Live session must NEVER carry OEM markers
rm -f /var/lib/solvionyx/oobe-enable \
      /var/lib/solvionyx/oobe-complete \
      /var/lib/solvionyx/oem-user || true

systemctl disable solvionyx-oobe.service >/dev/null 2>&1 || true
systemctl daemon-reload || true

# Kill GNOME Initial Setup completely
rm -f /etc/xdg/autostart/gnome-initial-setup-first-login.desktop || true
rm -f /usr/share/applications/gnome-initial-setup.desktop || true

EOF
fi

###############################################################################
# LIVE SESSION — FIX RUNTIME, PAM, SUDO, PERMISSIONS (CRITICAL)
###############################################################################
chroot_sh <<'EOF'
set -e

# 1) ENSURE RUNTIME FILESYSTEMS (run, tmp, pts)

mkdir -p /run /run/user /dev/pts /tmp /var/tmp
chmod 755 /run
chmod 1777 /tmp /var/tmp
chmod 755 /dev
chmod 755 /dev/pts

# 2) SYSTEMD MOUNTS (devpts + tmpfs)

cat > /etc/systemd/system/dev-pts.mount <<'EOL'
[Unit]
Description=DevPTS Mount
Before=systemd-user-sessions.service

[Mount]
What=devpts
Where=/dev/pts
Type=devpts
Options=gid=5,mode=620,ptmxmode=666

[Install]
WantedBy=multi-user.target
EOL

systemctl enable dev-pts.mount || true

# 3) ENSURE BASH + RUNTIME DIRS
# NOTE: liveuser is now created at build time (see above). live-config was
# purged from the squashfs; it no longer creates the account at runtime.

chmod 755 /bin/bash
mkdir -p /home
chmod 755 /home

# 4) FORCE PAM SESSION INITIALIZATION (GNOME + sudo)

sed -i 's/^session\s\+optional\s\+pam_systemd.so/session required pam_systemd.so/' \
  /etc/pam.d/common-session || true

# 5) ENSURE SUDO IS FUNCTIONAL (live-config handles liveuser sudo)

# Live user sudo will be created by live-config at runtime
# No hardcoded liveuser in ISO

# 6) CLEAN ANY POLICY BLOCKERS

rm -f /usr/sbin/policy-rc.d || true

# 7) RESET BROKEN LOGIN STATE

rm -rf /run/user/* || true
rm -rf /var/lib/gdm3/.cache || true

systemctl daemon-reexec || true
systemctl daemon-reload || true
EOF

###############################################################################
# OPTIONAL TTY FALLBACK INSTALLER
###############################################################################
log "Installing TTY fallback helper"
sudo tee "$CHROOT_DIR/usr/bin/solvionyx-tty-installer" >/dev/null <<'EOF'
#!/bin/sh
echo
echo "Solvionyx OS Aurora — TTY Installer Fallback"
echo "------------------------------------------"
echo "If the desktop fails to load, you can try:"
echo "  1) sudo systemctl start gdm3  (or your DM)"
echo "  2) Then run: calamares"
echo
echo "If GNOME won't start, reboot and use the 'Try (Live)' entry."
echo
sleep infinity
EOF
sudo chmod +x "$CHROOT_DIR/usr/bin/solvionyx-tty-installer"

sudo tee "$CHROOT_DIR/etc/systemd/system/solvionyx-tty-installer.service" >/dev/null <<'EOF'
[Unit]
Description=Solvionyx TTY Installer Helper
After=multi-user.target

[Service]
Type=simple
ExecStart=/usr/bin/solvionyx-tty-installer
StandardInput=tty
TTYPath=/dev/tty1
TTYReset=yes
TTYVHangup=yes
TTYVTDisallocate=yes

[Install]
WantedBy=multi-user.target
EOF

# DO NOT enable TTY fallback by default - it conflicts with GDM
# User can manually enable if needed: systemctl enable solvionyx-tty-installer.service
chroot_sh <<'EOF'
set -e
systemctl disable solvionyx-tty-installer.service >/dev/null 2>&1 || true
EOF

###############################################################################
# UNATTENDED UPGRADES + PERFORMANCE
###############################################################################
log "Enabling unattended upgrades + performance services"
chroot_sh <<'EOF'
set -e
CONF=/etc/apt/apt.conf.d/50unattended-upgrades
if [ -f "$CONF" ]; then
  sed -i -e 's|// *".*-security";|"origin=Debian,codename=bookworm-security";|' "$CONF" || true
fi
systemctl enable unattended-upgrades >/dev/null 2>&1 || true
systemctl enable power-profiles-daemon >/dev/null 2>&1 || true
EOF

###############################################################################
# REFRESH LIVE ISO INITRD — Solvionyx Plymouth + live-boot (before apt clean / ISO copy)
###############################################################################
log "Rebuilding live-boot initrd with Solvionyx Plymouth (ISO boot splash)"
chroot_sh <<'EOF'
set -e
dpkg -s live-boot >/dev/null 2>&1 || \
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    live-boot live-boot-initramfs-tools

for t in debian debian-theme; do
  rm -rf "/usr/share/plymouth/themes/${t}" 2>/dev/null || true
done
rm -f /usr/share/plymouth/themes/text/debian-logo.png 2>/dev/null || true
if [ ! -d /usr/share/plymouth/themes/details ]; then
  apt-get update -qq 2>/dev/null || true
  DEBIAN_FRONTEND=noninteractive apt-get install -y --reinstall plymouth-themes 2>/dev/null || true
  rm -rf /usr/share/plymouth/themes/debian /usr/share/plymouth/themes/debian-theme 2>/dev/null || true
fi

if [ -f /etc/plymouth/plymouthd.conf ]; then
  sed -i 's/^Theme=.*/Theme=solvionyx/' /etc/plymouth/plymouthd.conf
fi
update-alternatives --set default.plymouth \
  /usr/share/plymouth/themes/solvionyx/solvionyx.plymouth 2>/dev/null || true

_run_initramfs() {
  if [ -x /usr/sbin/update-initramfs.distrib ]; then
    /usr/sbin/update-initramfs.distrib "$@"
  elif [ -x /usr/sbin/update-initramfs ] && [ ! -L /usr/sbin/update-initramfs ]; then
    /usr/sbin/update-initramfs "$@"
  else
    return 1
  fi
}

for v in /boot/vmlinuz-*; do
  [ -f "$v" ] || continue
  kver="${v#/boot/vmlinuz-}"
  rm -f "/boot/initrd.img-${kver}" 2>/dev/null || true
  _run_initramfs -c -k "$kver" || _run_initramfs -u -k "$kver" || true
done
EOF

###############################################################################
# LIVE IMAGE HYGIENE (before squashfs)
###############################################################################
log "Cleaning apt cache + machine-id (live hygiene)"
chroot_sh <<'EOF'
set -e
rm -f /etc/machine-id || true
: > /etc/machine-id || true
rm -f /var/lib/dbus/machine-id || true
apt-get clean || true
rm -rf /var/lib/apt/lists/* || true
rm -rf /tmp/* /var/tmp/* || true
EOF

###############################################################################
# KERNEL + INITRD (copy into ISO live dir)
###############################################################################
VMLINUX="$(ls "$CHROOT_DIR"/boot/vmlinuz-* 2>/dev/null | head -n1 || true)"
INITRD="$(ls "$CHROOT_DIR"/boot/initrd.img-* 2>/dev/null | head -n1 || true)"
[ -n "$VMLINUX" ] || fail "Kernel image not found in chroot"

# Generate initrd if not present (chroot environment doesn't auto-generate)
if [ -z "$INITRD" ]; then
  log "Initrd not found, generating manually..."
  KERNEL_VER="${VMLINUX##*/vmlinuz-}"
  log "Generating initrd for kernel $KERNEL_VER"
  sudo chroot "$CHROOT_DIR" /bin/bash -c "DEBIAN_FRONTEND=noninteractive mkinitramfs -o /boot/initrd.img-$KERNEL_VER $KERNEL_VER" || fail "Failed to generate initrd"
  INITRD="$(ls "$CHROOT_DIR"/boot/initrd.img-* 2>/dev/null | head -n1 || true)"
fi

[ -n "$INITRD"  ] || fail "Initrd image not found in chroot after generation attempt"

KERNEL_VER="${VMLINUX##*/vmlinuz-}"
log "Detected kernel version: $KERNEL_VER"  

cp "$VMLINUX" "$LIVE_DIR/vmlinuz"
cp "$INITRD" "$LIVE_DIR/initrd.img"
log "✓ Live initrd.img saved to ISO dir — now purging live-boot from chroot"

###############################################################################
# REBUILD CLEAN INITRAMFS FOR INSTALLED SYSTEM
# IMPORTANT: live initrd.img is already saved above. Now PURGE live-boot from
# the chroot so mkinitramfs produces a clean disk-boot initramfs for the squashfs.
# File deletion alone is NOT enough — dpkg triggers re-add live-boot hooks.
# Purge removes the package AND unregisters its initramfs hooks via postrm.
###############################################################################
log "Purging live-boot packages from chroot (so squashfs has clean initramfs)..."
sudo chroot "$CHROOT_DIR" apt-get remove --purge -y \
  live-boot live-boot-initramfs-tools live-boot-doc \
  live-config live-config-systemd live-tools \
  2>&1 | tail -5 || true
sudo chroot "$CHROOT_DIR" apt-get autoremove --purge -y 2>&1 | tail -3 || true
log "  ✓ Live-boot packages purged from chroot"

# Belt-and-suspenders: remove any leftover hook files
sudo find "$CHROOT_DIR/usr/share/initramfs-tools/" -name '*live*' -delete 2>/dev/null || true
sudo find "$CHROOT_DIR/etc/initramfs-tools/scripts/" -name '*live*' -delete 2>/dev/null || true
sudo rm -f "$CHROOT_DIR/etc/initramfs-tools/conf.d/live-boot.conf"
sudo rm -f "$CHROOT_DIR/usr/share/initramfs-tools/conf.d/live-boot.conf"

log "Rebuilding clean initramfs (BOOT=local, no live-boot) for installed system..."

# Fix any broken dpkg state left by live-boot purge (initramfs-tools postinst
# may have failed with exit 127 if update-initramfs was still diverted).
# This ensures mkinitramfs runs from a properly configured initramfs-tools.
log "  Fixing broken dpkg state before initramfs rebuild..."
sudo chroot "$CHROOT_DIR" dpkg --configure -a 2>&1 | tail -5 || true
sudo chroot "$CHROOT_DIR" apt-get -f install -y 2>&1 | tail -5 || true

# Write BOOT=local + MODULES=most config
# CRITICAL: Delete zz-solvionyx-live.conf — it contains BOOT=live and sorts
# AFTER solvionyx.conf alphabetically (zz- prefix), so it wins and causes
# the installed initramfs to use BOOT=live with no live-boot hooks present,
# which means the root filesystem is never mounted → kernel panic exit 2.
sudo rm -f "$CHROOT_DIR/etc/initramfs-tools/conf.d/zz-solvionyx-live.conf"
sudo mkdir -p "$CHROOT_DIR/etc/initramfs-tools/conf.d"
printf 'COMPRESS=gzip\nBOOT=local\n' | sudo tee "$CHROOT_DIR/etc/initramfs-tools/conf.d/solvionyx.conf" >/dev/null
printf 'MODULES=most\n' | sudo tee "$CHROOT_DIR/etc/initramfs-tools/conf.d/driver-fix.conf" >/dev/null
# Also fix BOOT= in the base initramfs.conf to local
sudo sed -i 's/^BOOT=.*/BOOT=local/' "$CHROOT_DIR/etc/initramfs-tools/initramfs.conf" 2>/dev/null || true
log "  Written BOOT=local + MODULES=most to conf.d/ (zz-solvionyx-live.conf removed)"

# Rebuild initramfs — live-boot is now purged so mkinitramfs produces clean output
CLEAN_INITRD=0
for real_bin in \
    "$CHROOT_DIR/usr/sbin/update-initramfs.distrib" \
    "$CHROOT_DIR/usr/sbin/update-initramfs.real"; do
  if [ -f "$real_bin" ]; then
    REAL_BIN_INSIDE="${real_bin#$CHROOT_DIR}"
    if sudo chroot "$CHROOT_DIR" "$REAL_BIN_INSIDE" -c -k all 2>&1; then
      log "  ✓ Clean initramfs built via $REAL_BIN_INSIDE"
      CLEAN_INITRD=1
      break
    fi
  fi
done

# Fallback: mkinitramfs directly
if [ "$CLEAN_INITRD" = "0" ]; then
  log "  Falling back to mkinitramfs..."
  for kver in $(sudo ls "$CHROOT_DIR/boot/vmlinuz-"* 2>/dev/null | sed "s|$CHROOT_DIR/boot/vmlinuz-||"); do
    if sudo chroot "$CHROOT_DIR" mkinitramfs -o "/boot/initrd.img-${kver}" "${kver}" 2>&1; then
      log "  ✓ Clean initramfs built via mkinitramfs for $kver"
      CLEAN_INITRD=1
    fi
  done
fi

if [ "$CLEAN_INITRD" = "1" ]; then
  log "✓ Clean initramfs ready for squashfs"
else
  fail "FATAL: Could not rebuild clean initramfs — cannot produce bootable ISO"
fi

###############################################################################
# VERIFY INITRAMFS IS TRULY CLEAN (fail fast before wasting time on squashfs)
# Scan the rebuilt initramfs to confirm:
#   1. No live-boot hook scripts are present
#   2. BOOT=local is set in conf/initramfs.conf inside the initramfs
###############################################################################
log "Verifying rebuilt initramfs is clean (no live-boot, BOOT=local)..."
for kver in $(sudo ls "$CHROOT_DIR/boot/vmlinuz-"* 2>/dev/null | sed "s|$CHROOT_DIR/boot/vmlinuz-||"); do
  INITRD_FILE="$CHROOT_DIR/boot/initrd.img-${kver}"
  if [ ! -f "$INITRD_FILE" ]; then
    fail "FATAL: initrd.img-${kver} missing from chroot after rebuild"
  fi

  # Debian initramfs is multi-section: early uncompressed microcode cpio +
  # gzip-compressed main cpio. Plain "zcat | cpio" only sees the microcode
  # section and returns false-clean results. Use Python to find the real main
  # gzip section and scan it properly.
  LIVE_IN_INITRD=$(python3 - "$INITRD_FILE" <<'PYSCAN'
import sys, gzip, subprocess
data = open(sys.argv[1], "rb").read()
t = data.find(b"TRAILER!!!")
if t != -1:
    search_start = t + 10
    aligned = ((search_start + 511) // 512) * 512
    for off in range(aligned, min(aligned + 4096, len(data) - 2)):
        if data[off:off+2] == b"\x1f\x8b":
            try:
                d = gzip.decompress(data[off:])
                r = subprocess.run(["cpio", "-t"], input=d, capture_output=True)
                entries = r.stdout.decode()
                if "scripts/live" in entries or "hooks/live" in entries:
                    print("DIRTY")
                else:
                    boot_line = next((l for l in entries.splitlines() if "conf/initramfs.conf" in l), None)
                    print("CLEAN")
            except Exception:
                print("UNKNOWN")
            sys.exit()
print("UNKNOWN")
PYSCAN
  ) 2>/dev/null || LIVE_IN_INITRD="UNKNOWN"

  if [ "$LIVE_IN_INITRD" = "DIRTY" ]; then
    fail "FATAL: initrd.img-${kver} still contains live-boot scripts — squashfs would cause kernel panic"
  fi

  # Check effective BOOT= by extracting ALL conf.d files and replaying them
  # in alphabetical order (last-wins, same as initramfs /init does at runtime).
  # Previously only checked solvionyx.conf — missed zz-solvionyx-live.conf
  # which sorts after and overrides BOOT to 'live', causing kernel panic.
  BOOT_SETTING=$(python3 - "$INITRD_FILE" <<'PYSCAN2'
import sys, gzip, subprocess, io
data = open(sys.argv[1], "rb").read()
t = data.find(b"TRAILER!!!")
if t != -1:
    search_start = t + 10
    aligned = ((search_start + 511) // 512) * 512
    for off in range(aligned, min(aligned + 4096, len(data) - 2)):
        if data[off:off+2] == b"\x1f\x8b":
            try:
                d = gzip.decompress(data[off:])
                # List all conf.d files
                r = subprocess.run(["cpio", "-t"], input=d, capture_output=True)
                conf_files = sorted([l for l in r.stdout.decode().splitlines()
                                     if l.startswith("conf/conf.d/") and not l.endswith("/")])
                effective_boot = ""
                for cf in conf_files:
                    r2 = subprocess.run(["cpio", "-i", "--to-stdout", cf],
                                        input=d, capture_output=True)
                    for line in r2.stdout.decode().splitlines():
                        if line.startswith("BOOT="):
                            effective_boot = line.strip()
                if effective_boot:
                    print(effective_boot)
                else:
                    # Fall back to initramfs.conf
                    r3 = subprocess.run(["cpio", "-i", "--to-stdout", "conf/initramfs.conf"],
                                        input=d, capture_output=True)
                    for line in r3.stdout.decode().splitlines():
                        if line.startswith("BOOT="):
                            print(line.strip())
                            break
            except Exception as e:
                print("ERROR:" + str(e))
            sys.exit()
print("NOTFOUND")
PYSCAN2
  ) 2>/dev/null || BOOT_SETTING=""

  if [ -z "$BOOT_SETTING" ] || [ "$BOOT_SETTING" = "NOTFOUND" ]; then
    log "WARNING: effective BOOT= not found in initrd.img-${kver}"
  elif [ "$BOOT_SETTING" != "BOOT=local" ]; then
    fail "FATAL: initrd.img-${kver} effective boot setting is '$BOOT_SETTING' (expected BOOT=local) — initramfs will not mount root!"
  fi

  log "  ✓ initrd.img-${kver}: ${LIVE_IN_INITRD} (no live-boot), ${BOOT_SETTING:-BOOT not in conf.d}"
done
log "✓ All initramfs files verified clean"

###############################################################################
# PRE-SQUASHFS CLEANUP
###############################################################################
log "Unmounting chroot virtual filesystems before SquashFS"
umount_chroot_fs

###############################################################################
# PRE-SQUASHFS VERIFICATION
###############################################################################
log "Verifying tzdata in chroot before squashfs creation..."
if [ ! -d "$CHROOT_DIR/usr/share/zoneinfo" ]; then
  fail "CRITICAL: /usr/share/zoneinfo missing in CHROOT_DIR before squashfs"
fi
if ! sudo chroot "$CHROOT_DIR" dpkg -l tzdata 2>/dev/null | grep -q '^ii'; then
  fail "CRITICAL: tzdata package not installed in CHROOT_DIR"
fi
TZ_FILES=$(find "$CHROOT_DIR/usr/share/zoneinfo" -type f | wc -l)
log "✓ Found $TZ_FILES timezone files in chroot"
sudo chroot "$CHROOT_DIR" ls /usr/share/zoneinfo/America | head -10

###############################################################################
# SQUASHFS (zstd if supported, else fallback xz)
###############################################################################
log "Creating filesystem.squashfs"
SQUASH_COMP="zstd"
if ! mksquashfs -version 2>/dev/null | grep -qi 'zstd'; then
  log "squashfs-tools lacks zstd support; falling back to xz"
  SQUASH_COMP="xz"
fi

if [ "$SQUASH_COMP" = "zstd" ]; then
  sudo mksquashfs "$CHROOT_DIR" "$LIVE_DIR/filesystem.squashfs" \
    -comp zstd \
    -Xcompression-level 6 \
    -processors 2
else
  sudo mksquashfs "$CHROOT_DIR" "$LIVE_DIR/filesystem.squashfs" \
    -comp xz \
    -Xbcj x86 \
    -processors 2
fi

###############################################################################
# VERIFY SQUASHFS CONTENTS
###############################################################################
log "Verifying squashfs contains critical files..."

# Create temporary mount point
SQFS_CHECK_DIR="/tmp/sqfs-verify-$$"
mkdir -p "$SQFS_CHECK_DIR"

# Mount squashfs to verify contents
if sudo mount -t squashfs -o loop "$LIVE_DIR/filesystem.squashfs" "$SQFS_CHECK_DIR"; then
  # Check for timezone data
  if [ ! -d "$SQFS_CHECK_DIR/usr/share/zoneinfo" ]; then
    sudo umount "$SQFS_CHECK_DIR"
    rmdir "$SQFS_CHECK_DIR"
    fail "CRITICAL: timezone data missing from squashfs - tzdata not in filesystem"
  fi
  
  # Count timezone files as sanity check
  TZ_COUNT=$(find "$SQFS_CHECK_DIR/usr/share/zoneinfo"  -type f 2>/dev/null | wc -l)
  log "✓ Squashfs contains $TZ_COUNT timezone files"
  
  # Check for other critical directories
  for dir in /etc/sudoers.d /var/lib/dpkg /usr/share/zoneinfo; do
    if [ ! -d "$SQFS_CHECK_DIR$dir" ]; then
      log "WARNING: $dir missing from squashfs"
    fi
  done
  
  sudo umount "$SQFS_CHECK_DIR"
  rmdir "$SQFS_CHECK_DIR"
  log "✓ Squashfs verification complete"
else
  rmdir "$SQFS_CHECK_DIR"
  log "WARNING: Could not mount squashfs for verification (might be normal on WSL)"
fi

###############################################################################
# EFI FILES — grub-mkstandalone (embeds grub.cfg; no shim search-path issues)
###############################################################################
log "Building standalone GRUB EFI binary for live ISO"

# Write the live grub.cfg to a temp file so it can be embedded into the EFI binary
# NOTE: heredoc is unquoted so $VOLID expands at build time
GRUB_CFG_TEMP="$(mktemp /tmp/grub_live_cfg.XXXXXX)"
cat > "$GRUB_CFG_TEMP" <<GRUBCFGEOF
insmod part_gpt
insmod part_msdos
insmod fat
insmod iso9660
insmod all_video
insmod gfxterm

set timeout=10
set default=0

# Locate the ISO volume so /live/vmlinuz resolves correctly
if search --no-floppy --label --set=root "${VOLID}" ; then
  true
elif search --no-floppy --file --set=root /live/filesystem.squashfs ; then
  true
fi

menuentry "Install Solvionyx OS Aurora" {
  linux /live/vmlinuz boot=live components username=liveuser nopasswdlogin quiet splash systemd.unit=solvionyx-installer.target
  initrd /live/initrd.img
}

menuentry "Try Solvionyx OS Aurora (Live Demo)" {
  linux /live/vmlinuz boot=live components username=liveuser nopasswdlogin quiet splash
  initrd /live/initrd.img
}

submenu "Advanced Options" {
  menuentry "Recovery Mode (Safe Graphics)" {
    linux /live/vmlinuz boot=live components username=liveuser nopasswdlogin
    initrd /live/initrd.img
  }
  menuentry "Recovery Mode (NVIDIA)" {
    linux /live/vmlinuz boot=live components username=liveuser nopasswdlogin nouveau.modeset=0 modprobe.blacklist=nouveau,nvidiafb
    initrd /live/initrd.img
  }
  menuentry "Recovery Mode (AMD)" {
    linux /live/vmlinuz boot=live components username=liveuser nopasswdlogin amdgpu.modeset=0 radeon.modeset=0
    initrd /live/initrd.img
  }
}
GRUBCFGEOF

# Build a self-contained grubx64.efi with grub.cfg baked in.
# This avoids the Debian signed GRUB binary's search-path problem (it looks for
# /EFI/debian/grub.cfg and drops to a shell when it can't find it on a live ISO).
grub-mkstandalone \
  --format=x86_64-efi \
  --output="$ISO_DIR/EFI/BOOT/grubx64.efi" \
  --modules="part_gpt part_msdos fat iso9660 normal search search_label search_fs_uuid \
             all_video video video_bochs video_cirrus gfxterm gfxterm_background \
             png jpeg" \
  "boot/grub/grub.cfg=$GRUB_CFG_TEMP"

# BOOTX64.EFI = the same standalone binary (fallback EFI path for all UEFI firmware)
cp "$ISO_DIR/EFI/BOOT/grubx64.efi" "$ISO_DIR/EFI/BOOT/BOOTX64.EFI"

# Also place grub.cfg at standard ISO paths as a fallback for legacy GRUB installs
mkdir -p "$ISO_DIR/boot/grub"
cp "$GRUB_CFG_TEMP" "$ISO_DIR/boot/grub/grub.cfg"
cp "$GRUB_CFG_TEMP" "$ISO_DIR/EFI/BOOT/grub.cfg"
rm -f "$GRUB_CFG_TEMP"
log "✓ Standalone GRUB EFI built and placed"

###############################################################################
# OPTIONAL UKI
###############################################################################
log "Checking for systemd UKI stub (optional)"

STUB_SRC="$CHROOT_DIR/usr/lib/systemd/boot/efi/linuxx64.efi.stub"
UKI_IMAGE="$ISO_DIR/EFI/BOOT/solvionyx-uki.efi"
CMDLINE="root=/dev/ram0 rw quiet splash systemd.unit=graphical.target"

if [ -f "$STUB_SRC" ]; then
  log "UKI stub found — building Solvionyx UKI"
  objcopy \
    --add-section .osrel="$CHROOT_DIR/etc/os-release" --change-section-vma .osrel=0x20000 \
    --add-section .cmdline=<(echo -n "$CMDLINE") --change-section-vma .cmdline=0x30000 \
    --add-section .linux="$LIVE_DIR/vmlinuz" --change-section-vma .linux=0x2000000 \
    --add-section .initrd="$LIVE_DIR/initrd.img" --change-section-vma .initrd=0x3000000 \
    "$STUB_SRC" "$UKI_IMAGE"
else
  log "UKI stub not present — skipping UKI (Debian-safe)"
fi

###############################################################################
# EFI SYSTEM PARTITION IMAGE
###############################################################################
log "Creating EFI System Partition image"
dd if=/dev/zero of="$ESP_IMG" bs=1M count="$ESP_SIZE_MB"
mkfs.fat -F32 "$ESP_IMG"

mkdir -p /tmp/esp
sudo mount "$ESP_IMG" /tmp/esp
sudo mkdir -p /tmp/esp/EFI/BOOT
sudo cp -r "$ISO_DIR/EFI/BOOT/"* /tmp/esp/EFI/BOOT/
sudo umount /tmp/esp
rmdir /tmp/esp

cp "$ESP_IMG" "$ISO_DIR/efi.img"

###############################################################################
# BUILD ISO (UEFI bootable)
###############################################################################
log "Building ISO (UEFI bootable)"
xorriso -as mkisofs \
  -o "$BUILD_DIR/${ISO_NAME}.iso" \
  -V "$VOLID" \
  -iso-level 3 \
  -full-iso9660-filenames \
  -joliet -rock \
  -eltorito-alt-boot \
  -e efi.img \
  -no-emul-boot \
  "$ISO_DIR"

###############################################################################
# SECURE BOOT SIGNED ISO (optional)
###############################################################################
if [ -z "${SKIP_SECUREBOOT:-}" ] && need_cmd sbsign && [ -f "$SECUREBOOT_DIR/db.key" ] && [ -f "$SECUREBOOT_DIR/db.crt" ]; then
  log "Preparing Secure Boot signed ISO payload"
  rm -rf "$SIGNED_DIR"
  mkdir -p "$SIGNED_DIR"
  xorriso -osirrox on -indev "$BUILD_DIR/${ISO_NAME}.iso" -extract / "$SIGNED_DIR"

  DB_KEY="$SECUREBOOT_DIR/db.key"
  DB_CRT="$SECUREBOOT_DIR/db.crt"

  # Only sign what actually exists
  for f in "$SIGNED_DIR/EFI/BOOT/BOOTX64.EFI" \
           "$SIGNED_DIR/EFI/BOOT/grubx64.efi" \
           "$SIGNED_DIR/EFI/BOOT/solvionyx-uki.efi"; do
    [ -f "$f" ] || continue
    sbsign --key "$DB_KEY" --cert "$DB_CRT" --output "$f" "$f" || true
  done

  ESP_IMG_SIGNED="$BUILD_DIR/efi.signed.img"
  dd if=/dev/zero of="$ESP_IMG_SIGNED" bs=1M count="$ESP_SIZE_MB"
  mkfs.fat -F32 "$ESP_IMG_SIGNED"

  mkdir -p /tmp/esp
  sudo mount "$ESP_IMG_SIGNED" /tmp/esp
  sudo mkdir -p /tmp/esp/EFI/BOOT
  sudo cp -r "$SIGNED_DIR/EFI/BOOT/"* /tmp/esp/EFI/BOOT/
  sudo umount /tmp/esp
  rmdir /tmp/esp

  cp "$ESP_IMG_SIGNED" "$SIGNED_DIR/efi.img"

  log "Building final signed ISO"
  xorriso -as mkisofs \
    -o "$BUILD_DIR/$SIGNED_NAME" \
    -V "$VOLID" \
    -iso-level 3 \
    -full-iso9660-filenames \
    -joliet -rock \
    -eltorito-alt-boot \
    -e efi.img \
    -no-emul-boot \
    "$SIGNED_DIR"

  XZ_OPT="-T2 -6" xz -f "$BUILD_DIR/$SIGNED_NAME"
  sha256sum "$BUILD_DIR/$SIGNED_NAME.xz" > "$BUILD_DIR/SHA256SUMS.txt"
  log "SIGNED BUILD COMPLETE — $EDITION → $BUILD_DIR/$SIGNED_NAME.xz"
else
  log "Secure Boot signing skipped (missing keys/tools or CI)."
  XZ_OPT="-T2 -6" xz -f "$BUILD_DIR/${ISO_NAME}.iso"
  sha256sum "$BUILD_DIR/${ISO_NAME}.iso.xz" > "$BUILD_DIR/SHA256SUMS.txt"
  log "BUILD COMPLETE — $EDITION → $BUILD_DIR/${ISO_NAME}.iso.xz"
fi
 