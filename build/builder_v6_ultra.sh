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
chmod 1777 /tmp /var/tmp

export GIT_TERMINAL_PROMPT=0

###############################################################################
# HELPERS
###############################################################################
log()  { echo "[BUILD] $*"; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

# Copies a file into the chroot, fixing CRLF line endings on the way
# (critical for shebang lines -- "#!/bin/bash\r" fails with "bad
# interpreter"). Moved here from much further down in this script: it used
# to be defined right before Phase 3's AI install block, which happened to
# work only because every OTHER call site was also below that point. The
# Solviony ID and Solvy install blocks (Milestone 2 / Prompt A) both call
# this earlier in the script than that, which a bash function must not do
# -- defining it here, before every call site, is the actual fix rather
# than another coincidental ordering.
copy_unix_file() {
  local src="$1"
  local dst="$2"
  local mode="$3"
  sed 's/\r$//' "$src" | sudo tee "$dst" >/dev/null
  sudo chmod "$mode" "$dst"
}
need_cmd() { command -v "$1" >/dev/null 2>&1; }

###############################################################################
# PARAMETERS
###############################################################################
EDITION="${1:-gnome}"                # gnome | xfce | kde/plasma
GAMING="${2:-0}"                     # 0 | 1 -- Milestone 6, gates ALL gaming
                                      # packages so the base ISO doesn't grow;
                                      # same positional-arg + string-compare
                                      # mechanism as EDITION above, not a new one.
BASE_FLAVOR="${BASE_FLAVOR:-debian}" # debian | ubuntu (future-ready)
DEBIAN_SUITE="${DEBIAN_SUITE:-bookworm}"
DEBIAN_MIRROR="${DEBIAN_MIRROR:-http://deb.debian.org/debian}"

DATE="$(date +%Y.%m.%d)"
EDITION_LABEL="$EDITION"
[ "$GAMING" = "1" ] && EDITION_LABEL="${EDITION}-gaming"
ISO_NAME="Solvionyx-Aurora-${EDITION_LABEL}-${DATE}"
SIGNED_NAME="secureboot-${ISO_NAME}.iso"

###############################################################################
# PATHS (repo-relative)
###############################################################################
SCRIPT_DIR="${SOLVIONYX_SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
REPO_ROOT="${SOLVIONYX_REPO_ROOT:-$(cd "$SCRIPT_DIR/.." && pwd)}"

###############################################################################
# RUN FROM AN IMMUTABLE SNAPSHOT OF THIS SCRIPT
###############################################################################
# bash does not load a script into memory: it keeps the file open on a
# descriptor and reads more of it as execution advances (see /proc/<pid>/fdinfo
# -- the offset climbs through the run). Editing this file while a build is in
# flight therefore shifts every byte after the cursor underneath the running
# shell, which silently skips or garbles whatever it has not read yet.
#
# That is not hypothetical: on 2026-09-10 an edit that inserted a new install
# step mid-build made bash step straight over the inserted block -- the build
# logged the step before it and the step after it, and the extension it was
# supposed to install was simply absent from the chroot. No error, no warning,
# and an ISO that matched no single version of this script.
#
# Re-exec from a private copy so the tracked file can be edited freely while a
# build runs. SCRIPT_DIR/REPO_ROOT are handed down because BASH_SOURCE points
# at the snapshot in /tmp after the exec.
if [ -z "${SOLVIONYX_BUILD_SNAPSHOT:-}" ]; then
  # X's at the END of the template: GNU mktemp accepts them mid-name, BSD
  # mktemp (macOS) does not and would hand back the literal template.
  _snapshot="$(mktemp "${TMPDIR:-/var/tmp}/solvionyx-builder-XXXXXXXX")"
  cat "${BASH_SOURCE[0]}" > "$_snapshot"
  chmod 700 "$_snapshot"

  # Snapshot the ASSETS too, not just this script.
  #
  # Freezing the script alone was only half the problem. The builder reads
  # branding/, welcome-app/, solviony-ai/, gnome-extensions/ and the rest
  # straight from the working tree, at whatever moment each copy step happens
  # to run -- which is minutes or hours into the build. Editing any of them
  # mid-build silently mixes versions into the image.
  #
  # That is not hypothetical either: on 2026-09-14 a build copied
  # solvionyx-ai.service AFTER it had been rewritten from a system unit to a
  # user unit, installing a user unit into /etc/systemd/system, while
  # solvy_endpoint.py -- added in the same edit -- was never copied at all
  # because that step did not exist in the frozen script. Every Solvy client
  # in that image would have failed on import.
  #
  # The tree is ~51 MB without .git, so a copy costs a second and removes the
  # whole class of problem.
  _snapdir="$(mktemp -d "${TMPDIR:-/var/tmp}/solvionyx-tree-XXXXXXXX")"
  # The loose db.key.b64 / db.crt.b64 in the repo ROOT are excluded: they are
  # untracked leftovers that decode to a real private key, and the build does
  # not read them. The patterns are anchored to ./ on purpose -- an unanchored
  # --exclude='db.key*' matches by basename and would also have swallowed
  # secureboot/db.key, silently turning signing off.
  #
  # secureboot/ itself IS copied, because signing needs it. The snapshot
  # directory is 0700 and the build runs as root, which is no weaker than
  # where that key already sits.
  tar -C "$REPO_ROOT" \
      --exclude=.git --exclude=solvionyx_build --exclude='*.iso' \
      --exclude='*.log' --exclude=__pycache__ \
      --exclude='./db.key.b64' --exclude='./db.crt.b64' \
      -cf - . | tar -C "$_snapdir" -xf -
  chmod 700 "$_snapdir"

  export SOLVIONYX_BUILD_SNAPSHOT="$_snapshot"
  export SOLVIONYX_BUILD_TREE="$_snapdir"
  export SOLVIONYX_SCRIPT_DIR="$_snapdir/build"
  export SOLVIONYX_REPO_ROOT="$_snapdir"
  log "Running from snapshot $_snapshot"
  log "Assets frozen at $_snapdir (source: $REPO_ROOT)"
  exec bash "$_snapshot" "$@"
fi
# The snapshot is deleted by umount_chroot_fs, which the EXIT trap installed
# further down already calls. Setting a second EXIT trap here would just be
# replaced by that one.

BRANDING_SRC="$REPO_ROOT/branding"
CALAMARES_SRC="$REPO_ROOT/branding/calamares"
WELCOME_SRC="$REPO_ROOT/welcome-app"
SECUREBOOT_DIR="$REPO_ROOT/secureboot"
SOLVY_SRC="$REPO_ROOT/solvy"

###############################################################################
# BRANDING CANONICAL ASSETS
###############################################################################
SOLVIONYX_LOGO="$BRANDING_SRC/logo/solvionyx-logo.png"
[ -f "$SOLVIONYX_LOGO" ] || fail "Missing canonical logo: $SOLVIONYX_LOGO"

AURORA_WALL="$BRANDING_SRC/wallpapers/solvionyx-aurora.png"
if [ ! -f "$AURORA_WALL" ]; then
  # aurora-bg.jpg is the actual tracked asset; this is only a safety net for
  # if it's ever renamed without updating the line above.
  AURORA_WALL="$(ls "$BRANDING_SRC/wallpapers/"* 2>/dev/null | head -n1 || true)"
fi
: "${AURORA_WALL:=}"

###############################################################################
# PREFLIGHT: configuration that must agree before a 45-minute build starts
###############################################################################
# enableLuksAutomatedPartitioning lives in partition.conf; cryptsetup-initramfs
# lives in the package list. Neither knows about the other, and the failure
# when they disagree is invisible until someone has already encrypted their
# disk and rebooted into an initramfs that cannot ask for the passphrase.
# Check it in the first second of the build rather than the last.
if [ -x "$SCRIPT_DIR/check_luks_support.sh" ]; then
  bash "$SCRIPT_DIR/check_luks_support.sh" \
    || fail "encrypted installs are offered but the image cannot boot them"
fi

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
  # Also the /tmp snapshot this run is executing from (see the re-exec guard
  # near the top). Safe to unlink while running: the kernel keeps the open
  # descriptor alive until the process exits.
  [ -n "${SOLVIONYX_BUILD_SNAPSHOT:-}" ] && rm -f "$SOLVIONYX_BUILD_SNAPSHOT"
  return 0
}

# The frozen asset tree is read from all the way through the build, so it can
# only be removed when the process is genuinely finished. It deliberately does
# NOT live in umount_chroot_fs(): that is called mid-build during the clean
# phase, and putting the removal there deleted the tree seconds after creating
# it. The build then ran for another nine thousand log lines before the first
# step that actually reads a snapshot file failed.
_cleanup_build_tree() {
  [ -n "${SOLVIONYX_BUILD_TREE:-}" ] && [ -d "${SOLVIONYX_BUILD_TREE}" ] \
    && rm -rf "${SOLVIONYX_BUILD_TREE}"
  return 0
}

# ERR calls fail(), which exits, which fires the EXIT trap -- so the tree is
# cleaned on both the success and the failure path without being named twice.
trap 'umount_chroot_fs; fail "Build failed at line $LINENO"' ERR
trap 'umount_chroot_fs; _cleanup_build_tree' EXIT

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
  # Real bug found and fixed here, 2026-09-07 (Milestone 7, Issue 3 stability
  # sweep): this list checked for debootstrap, but the chroot-creation step
  # below actually calls mmdebstrap (a WSL2-reliability workaround, see that
  # section's own comment) -- mmdebstrap was never checked for or installed
  # by this function, so a fresh build host without it already present
  # would pass this check silently and then fail minutes later with
  # "mmdebstrap: command not found". Reproduced directly: a clean Lima VM
  # clone had debootstrap but not mmdebstrap, and hit exactly this failure
  # before this fix.
  for c in sudo debootstrap mmdebstrap mksquashfs xorriso objcopy mkfs.fat dd sha256sum xz; do
    need_cmd "$c" || missing+=("$c")
  done
  if (( ${#missing[@]} > 0 )); then
    sudo apt-get update
    sudo apt-get install -y \
      debootstrap mmdebstrap squashfs-tools xorriso binutils dosfstools coreutils xz-utils \
      gawk sed grep findutils
  fi

  # Second real bug found in the same sweep: the bootstrap step below has
  # called `mmdebstrap --keyring=/usr/share/keyrings/debian-archive-keyring.gpg`
  # for as long as this script has had that line, right after a comment
  # reading "Install debian keyring for GPG verification" -- but no install
  # command for that keyring ever followed the comment. On a Debian-based
  # build host the file already exists as part of the base OS, masking the
  # gap; on any non-Debian host (confirmed by reproducing this directly on
  # an Ubuntu 24.04 host, which ships only ubuntu-archive-keyring.gpg) the
  # build fails immediately with "keyring ... does not exist". Fixed at the
  # actual point of use, not just here, since installing it only fixes it
  # for hosts that already have apt configured with it as a real package
  # (true for both Debian and Ubuntu, confirmed -- it's in Ubuntu's
  # universe component).
  if [ ! -f /usr/share/keyrings/debian-archive-keyring.gpg ]; then
    sudo apt-get update
    sudo apt-get install -y debian-archive-keyring \
      || fail "debian-archive-keyring is required to bootstrap a Debian chroot via mmdebstrap and could not be installed"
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
  "$ISO_DIR/.disk" \
  "$SIGNED_DIR" \
  "$UKI_DIR"

# grubx64.efi's own embedded early-boot config (baked in by grub-mkstandalone,
# not anything in EFI/BOOT/grub.cfg below) searches every device for
# /.disk/info and /.disk/mini-info to find its own root before it will load
# the real grub.cfg -- a live-build/debian-cd convention this from-scratch
# builder never produced. Without it grub can't set $root at all and drops
# straight to a rescue prompt, with no menu and no way forward -- confirmed
# by booting this exact ISO under qemu+OVMF with a serial console: "Welcome
# to GRUB!", "error: no such device: /.disk/info.", "error: no such device:
# /.disk/mini-info.", then nothing -- parked, forever, on a real install
# attempt and on this repo's own boot-tested history alike. Content is not
# parsed; grub's search only checks that a file exists at the path.
echo "Solvionyx OS Aurora - Live/Install $DATE - $EDITION_LABEL amd64" \
  > "$ISO_DIR/.disk/info"
cp "$ISO_DIR/.disk/info" "$ISO_DIR/.disk/mini-info"

# README.diskdefines: the standard debian-cd file that VMware (and other
# tools -- GParted, some installers) parse to auto-detect the guest OS from
# an ISO, rather than guessing from the boot catalog. Its absence is why
# VMware Workstation reports "Could not detect which operating system is in
# this disc image" on this ISO -- confirmed absent, and this is exactly the
# file real Debian/Ubuntu media ship for this purpose. DISKNAME names both
# Solvionyx and its real Debian base, since VMware's own detection matches
# known-distro substrings and "Solvionyx" alone is not one of them; this
# gives it the best real chance of falling back to recognizing Debian rather
# than nothing. This is identification metadata only, parsed after a tool
# already knows how to read the disc -- it has no effect on whether the ISO
# actually boots, which is what /.disk/info above is for.
cat > "$ISO_DIR/README.diskdefines" <<EOF
#define DISKNAME  Solvionyx OS Aurora (Debian GNU/Linux 12 "Bookworm") - $EDITION_LABEL amd64 LIVE $DATE
#define TYPE  binary
#define TYPEbinary  1
#define ARCH  amd64
#define ARCHamd64  1
#define DISKNUM  1
#define DISKNUM1  1
#define TOTALNUM  0
#define TOTALNUM0  1
EOF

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

# debian-archive-keyring (installed by ensure_host_deps if missing) provides
# the --keyring path mmdebstrap uses below to verify the bookworm repo.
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
      gnome-initial-setup
      gnome-software
      gnome-tweaks
      gnome-shell-extension-dashtodock
      gnome-shell-extension-appindicator
      gnome-shell-extensions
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

# Suppress initramfs regeneration during the package install.
#
# This used to divert update-initramfs and depmod and drop /bin/true symlinks
# at their paths. That mechanism is why two builds shipped/aborted with no
# initramfs and no modules.dep, and it is unfixable in place:
#   * dpkg-divert --remove --rename prints "Removing ..." BEFORE attempting the
#     rename and silently rolls back when the destination is occupied, so the
#     stub made every removal a no-op that looked like a success;
#   * live-tools (required by live-boot and live-config, so it cannot be
#     purged) adds its own diversion mid-install and parks whatever is at the
#     path -- our stub -- under .orig.initramfs-tools, so even a correct
#     --rename restored the stub.
# initramfs-tools has a supported switch for exactly this. Use it: no
# diversions, no symlink swapping, nothing to restore incorrectly.
mkdir -p /etc/initramfs-tools
if [ -f /etc/initramfs-tools/update-initramfs.conf ]; then
  cp -a /etc/initramfs-tools/update-initramfs.conf \
        /etc/initramfs-tools/update-initramfs.conf.solvionyx-orig
  sed -i 's/^update_initramfs=.*/update_initramfs=no/' \
        /etc/initramfs-tools/update-initramfs.conf
else
  echo 'update_initramfs=no' > /etc/initramfs-tools/update-initramfs.conf
fi
grep -q '^update_initramfs=no' /etc/initramfs-tools/update-initramfs.conf \
  || echo 'update_initramfs=no' >> /etc/initramfs-tools/update-initramfs.conf
echo "[BUILD] initramfs updates suppressed for the package install"

# depmod is deliberately NOT disabled. Stubbing it is what left both kernels
# without modules.dep; it costs seconds per kernel and correctness matters more.

echo "===== UPDATING APT ====="
apt-get update

echo "===== INSTALLING PACKAGES (this takes 15-30 minutes) ====="
# Try to fix any broken packages first
apt-get install -f -y || true

# (No diversion juggling here any more -- update_initramfs=no handles it.)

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
    packagekit gdebi-core flatpak gnome-software-plugin-flatpak \
    python3-secretstorage qrencode \
    zenity \
    openssh-server \
    python3-venv python3-pip python3-pyaudio alsa-utils \
    mesa-vulkan-drivers mesa-utils \
    firmware-linux firmware-linux-nonfree firmware-iwlwifi \
    live-boot live-boot-initramfs-tools live-config live-config-systemd \
    wmctrl \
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
    # live-tools' own diversion is legitimate; leave it alone and just retry.
    dpkg --configure -a
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends live-tools || echo "live-tools install failed, continuing without it..."
  fi
fi
echo "Skipping live-tools (broken package in Debian 12)"

# Re-enable initramfs generation.
#
# Nothing to un-divert and nothing to un-stub: the install phase only flipped
# update_initramfs in initramfs-tools' own config, so restoring is a one-line
# change that cannot half-succeed the way the old symlink dance did.
if [ -f /etc/initramfs-tools/update-initramfs.conf.solvionyx-orig ]; then
  mv -f /etc/initramfs-tools/update-initramfs.conf.solvionyx-orig \
        /etc/initramfs-tools/update-initramfs.conf
else
  sed -i 's/^update_initramfs=.*/update_initramfs=yes/' \
        /etc/initramfs-tools/update-initramfs.conf 2>/dev/null || true
fi
if grep -q '^update_initramfs=no' /etc/initramfs-tools/update-initramfs.conf 2>/dev/null; then
  echo "[BUILD] FATAL: update_initramfs is still 'no' after restore"
  exit 1
fi
echo "[BUILD] ✓ initramfs updates re-enabled"

# Drop every kernel but the newest BEFORE any initramfs is generated.
#
# mmdebstrap installs linux-image-amd64 during bootstrap; the apt upgrade in
# the package phase then pulls a newer one and Debian keeps both. The image was
# shipping 6.1.0-50 alongside 6.1.0-53 -- a second kernel, a second module
# tree, and a second ~80 MB initramfs generated for a kernel nothing boots.
#
# Done here, before generation, so the time is saved as well as the space.
# This touches boot, so it is deliberately conservative: it only ever removes
# packages when a strictly newer one is installed, it never removes the one
# the metapackage points at, and it aborts the build rather than leaving a
# machine with no kernel at all.
# NOTE: this lives inside an UNQUOTED heredoc (<<EOFSCRIPT), so every \$ that
# must survive into the chroot script has to be escaped -- an unescaped one is
# expanded by the OUTER shell, where it is unset, and `set -u` turns that into
# "unbound variable" before the script is even written. The surrounding code
# escapes for the same reason.
NEWEST_KERNEL="\$(ls -1 /lib/modules 2>/dev/null | sort -V | tail -n1)"
if [ -z "\$NEWEST_KERNEL" ]; then
  echo "[BUILD] FATAL: no kernel module trees under /lib/modules"
  exit 1
fi
echo "[BUILD] newest kernel is \$NEWEST_KERNEL"

for _old in \$(ls -1 /lib/modules 2>/dev/null | sort -V); do
  [ "\$_old" = "\$NEWEST_KERNEL" ] && continue
  _pkg="linux-image-\$_old"
  if dpkg-query -W -f='\${Status}' "\$_pkg" 2>/dev/null | grep -q "install ok installed"; then
    echo "[BUILD] removing superseded kernel \$_pkg"
    DEBIAN_FRONTEND=noninteractive apt-get purge -y "\$_pkg" >/dev/null 2>&1 \\
      || echo "[BUILD] WARNING: could not purge \$_pkg; leaving it in place"
  fi
  # A module tree with no owning package is dead weight either way.
  if [ -d "/lib/modules/\$_old" ] && \\
     ! dpkg-query -W -f='\${Status}' "linux-image-\$_old" 2>/dev/null | grep -q "install ok installed"; then
    rm -rf "/lib/modules/\$_old"
    rm -f "/boot/vmlinuz-\$_old" "/boot/initrd.img-\$_old" \\
          "/boot/System.map-\$_old" "/boot/config-\$_old"
  fi
done

# Whatever happened above, a bootable kernel has to remain.
if [ ! -d "/lib/modules/\$NEWEST_KERNEL" ] || [ ! -e "/boot/vmlinuz-\$NEWEST_KERNEL" ]; then
  echo "[BUILD] FATAL: kernel \$NEWEST_KERNEL did not survive the cleanup"
  ls -la /boot /lib/modules 2>&1 | sed 's/^/[BUILD]        /'
  exit 1
fi
echo "[BUILD] ✓ single kernel retained: \$NEWEST_KERNEL"

# Resolve the REAL initramfs-tools binary. live-tools diverts
# /usr/sbin/update-initramfs to its own wrapper; call the genuine one directly
# so generation does not depend on that wrapper's behaviour. The live-boot
# hooks live in /usr/share/initramfs-tools/hooks and are picked up either way.
UPDATE_INITRAMFS=/usr/sbin/update-initramfs
if [ -x /usr/sbin/update-initramfs.orig.initramfs-tools ]; then
  UPDATE_INITRAMFS=/usr/sbin/update-initramfs.orig.initramfs-tools
fi
if [ ! -x "\$UPDATE_INITRAMFS" ]; then
  echo "[BUILD] FATAL: no usable update-initramfs found"
  ls -l /usr/sbin/update-initramfs* 2>&1 | sed 's/^/[BUILD]        /'
  exit 1
fi
echo "[BUILD] using \$UPDATE_INITRAMFS"

if [ ! -e /sbin/depmod ]; then
  echo "[BUILD] FATAL: /sbin/depmod is missing"
  exit 1
fi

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

# Verify live-boot hooks exist before generation
if [ ! -f /usr/share/initramfs-tools/hooks/live ]; then
  echo "[BUILD] ERROR: live-boot hooks not found at /usr/share/initramfs-tools/hooks/live"
  echo "[BUILD] Attempting to reinstall live-boot-initramfs-tools..."
  apt-get install --reinstall -y live-boot-initramfs-tools || true
fi

# Rebuild module dependency data BEFORE generating any initramfs. depmod now
# runs normally during the install, but re-running it here is cheap and
# guarantees modules.dep is complete and current for every installed kernel --
# without it the kernel loads no modules at boot and update-initramfs cannot
# resolve module dependencies.
if ls /boot/vmlinuz-* >/dev/null 2>&1; then
  for v in /boot/vmlinuz-*; do
    kver="\${v#/boot/vmlinuz-}"
    if [ -d "/lib/modules/\$kver" ]; then
      echo "[BUILD] Running depmod for \$kver"
      depmod -a "\$kver" || echo "[BUILD] WARNING: depmod failed for \$kver"
    fi
  done
fi

# Remove old initramfs to force fresh generation with live-boot hooks
rm -f /boot/initrd.img-*
if ls /boot/vmlinuz-* >/dev/null 2>&1; then
  for v in /boot/vmlinuz-*; do
    kver="\${v#/boot/vmlinuz-}"
    echo "[BUILD] Creating fresh initramfs for \$kver with live-boot hooks"
    "\$UPDATE_INITRAMFS" -c -k "\$kver" || true
  done
fi

# Every installed kernel must end up with modules.dep and a matching initramfs,
# and /initrd.img must resolve. Fail loudly here rather than ship a dead ISO.
if ! ls /boot/vmlinuz-* >/dev/null 2>&1; then
  echo "[BUILD] FATAL: no kernel installed in the chroot"
  exit 1
fi
for v in /boot/vmlinuz-*; do
  kver="\${v#/boot/vmlinuz-}"
  if [ -d "/lib/modules/\$kver" ] && [ ! -f "/lib/modules/\$kver/modules.dep" ]; then
    echo "[BUILD] FATAL: /lib/modules/\$kver/modules.dep missing after depmod"
    exit 1
  fi
  if [ ! -f "/boot/initrd.img-\$kver" ]; then
    echo "[BUILD] FATAL: no initramfs generated for \$kver"
    exit 1
  fi
done
if [ -L /initrd.img ] && [ ! -e /initrd.img ]; then
  echo "[BUILD] FATAL: /initrd.img is a dangling symlink (-> \$(readlink /initrd.img))"
  exit 1
fi
echo "[BUILD] ✓ modules.dep + initramfs present for every installed kernel"

# Verify live-boot hooks are present
# NB: [ -f /boot/initrd.img-* ] silently fails with more than one kernel
# installed ("too many arguments"), which skipped this check entirely.
_initrd_check=\$(ls -1 /boot/initrd.img-* 2>/dev/null | head -1)
if [ -n "\$_initrd_check" ]; then
  echo "[BUILD] Verifying live-boot hooks in \$_initrd_check..."
  unmkinitramfs "\$_initrd_check" /tmp/initrd-check || true
  # -e, not -d. In live-boot, scripts/live is the boot SCRIPT -- a ~1.2 KB
  # file that sources /bin/live-boot -- not a directory. Testing -d reported
  # "live-boot hooks NOT found" on every build that ever ran this check, while
  # the hooks were sitting right there. A false alarm in a build log is worse
  # than no check: it trains you to ignore the warnings that matter.
  #
  # /bin/live-boot is checked too, since that is what the script sources and
  # its absence would be the real failure.
  if { [ -e /tmp/initrd-check/main/scripts/live ] || [ -e /tmp/initrd-check/scripts/live ]; } \
     && { [ -e /tmp/initrd-check/main/bin/live-boot ] || [ -e /tmp/initrd-check/bin/live-boot ] \
          || [ -e /tmp/initrd-check/main/usr/bin/live-boot ]; }; then
    echo "[BUILD] ✓ live-boot hooks confirmed in initramfs"
  else
    echo "[BUILD] ✗ WARNING: live-boot hooks NOT found in initramfs"
  fi
  rm -rf /tmp/initrd-check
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
# OS IDENTITY (Solvionyx branding, but Debian base)
###############################################################################
log "Writing Solvionyx OS identity"
chroot_sh <<'EOF'
set -e
cat > /usr/lib/os-release <<'EOL'
NAME="Solvionyx OS"
PRETTY_NAME="Solvionyx OS Aurora"
ID=solvionyx
ID_LIKE=debian
VERSION="Aurora"
VERSION_ID=aurora
# Every URL here is fetched by real software: GNOME's About panel links
# HOME_URL, and distro tooling reads SUPPORT_URL and BUG_REPORT_URL. All three
# were checked on 2026-09-15 and only the product page answered.
#
#   solviony.com                              200 but is the company site, not
#                                             the OS -- HOME_URL should name
#                                             the product
#   solviony.com/support                      404
#   github.com/solviony/Solvionyx-OS          404 -- wrong org entirely; the
#                                             repository is under
#                                             Moonbridgesystems, which itself
#                                             404s anonymously because it is
#                                             private
#
# BUG_REPORT_URL pointing at a product page is a stopgap, not a good end state.
# Change it to the real issues URL the moment the repository is public.
HOME_URL="https://solviony.com/products/solvionyx-os"
SUPPORT_URL="https://solviony.com/products/solvionyx-os"
BUG_REPORT_URL="https://solviony.com/products/solvionyx-os"
LOGO=solvionyx
EOL
[ -e /etc/os-release ] || ln -s /usr/lib/os-release /etc/os-release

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
sudo install -d "$CHROOT_DIR/usr/share/icons/hicolor/256x256/apps"
sudo install -m 0644 "$SOLVIONYX_LOGO" "$CHROOT_DIR/usr/share/icons/hicolor/256x256/apps/solvionyx.png"

# The square mark, separate from the wordmark. solvionyx-logo.png is 714x140,
# so anything asking for a square icon (the greeter's 56px lockup slot, for
# one) squashes it. This is the 222x222 white-ink mark, which is what those
# slots actually want on a dark surface.
_MARK="$BRANDING_SRC/logo/OS default logo dark mode.png"
if [ -f "$_MARK" ]; then
  sudo install -m 0644 "$_MARK" "$CHROOT_DIR/usr/share/pixmaps/solvionyx-mark.png"
  log "✓ Solvionyx square mark installed (solvionyx-mark.png)"
else
  fail "Missing square mark: $_MARK"
fi

# Solvy's own icon, as a proper multi-size hicolor entry rather than one
# oversized PNG. Every Solvy .desktop says Icon=solvy, so the launcher, the
# tray and the welcome screen's Open Solvy card all resolve to this. Without
# the size set they fell back to the stock `assistant` glyph.
if [ -d "$BRANDING_SRC/solvy/icons" ]; then
  _solvy_sizes=0
  for _d in "$BRANDING_SRC"/solvy/icons/*x*/; do
    [ -d "$_d" ] || continue
    _sz="$(basename "$_d")"
    [ -f "$_d/solvy.png" ] || continue
    sudo install -d "$CHROOT_DIR/usr/share/icons/hicolor/$_sz/apps"
    sudo install -m 0644 "$_d/solvy.png" \
      "$CHROOT_DIR/usr/share/icons/hicolor/$_sz/apps/solvy.png"
    _solvy_sizes=$((_solvy_sizes + 1))
  done
  [ "$_solvy_sizes" -gt 0 ] || fail "branding/solvy/icons has no <size>x<size>/solvy.png"
  sudo install -m 0644 "$BRANDING_SRC/solvy/icons/256x256/solvy.png" \
    "$CHROOT_DIR/usr/share/pixmaps/solvy.png"
  log "✓ Solvy icon installed ($_solvy_sizes sizes + pixmap)"
else
  fail "Missing Solvy icon set: $BRANDING_SRC/solvy/icons"
fi

sudo install -d "$CHROOT_DIR/usr/share/backgrounds/solvionyx"
sudo cp -a "$BRANDING_SRC/wallpapers/." "$CHROOT_DIR/usr/share/backgrounds/solvionyx/" || true

# libadwaita recolouring.
#
# Settings, Files, Software, Text Editor and Calculator are libadwaita, which
# compiles its stylesheet into the binary and ignores GTK themes outright --
# verified on a running install where gtk-theme was 'Solvionyx-Aurora' and all
# of them were still stock. That is the whole of "the Aurora theme did not
# reach everywhere".
#
# libadwaita does support RECOLOURING: it draws from named colours and loads
# the user stylesheet after its own, so redefining those names restyles the
# application. It buys colour, not layout.
#
# PER USER, because GTK 4 reads only $XDG_CONFIG_HOME/gtk-4.0/gtk.css and has
# no system-wide equivalent. /etc/skel covers accounts created later; the loop
# below covers the ones that already exist (the installer creates the first
# user before this file lands).
if [ -f "$BRANDING_SRC/apt/51solvionyx-unattended" ]; then
  sudo install -d "$CHROOT_DIR/etc/apt/apt.conf.d"
  copy_unix_file "$BRANDING_SRC/apt/51solvionyx-unattended" \
    "$CHROOT_DIR/etc/apt/apt.conf.d/51solvionyx-unattended" 644
  log "✓ unattended-upgrades will accept Solvionyx updates"
fi

if [ -f "$BRANDING_SRC/gtk-theme/gtk-4.0/gtk.css" ]; then
  sudo install -d "$CHROOT_DIR/etc/skel/.config/gtk-4.0"
  copy_unix_file "$BRANDING_SRC/gtk-theme/gtk-4.0/gtk.css" \
    "$CHROOT_DIR/etc/skel/.config/gtk-4.0/gtk.css" 644
  sudo install -d "$CHROOT_DIR/usr/share/solvionyx/gtk-4.0"
  copy_unix_file "$BRANDING_SRC/gtk-theme/gtk-4.0/gtk.css" \
    "$CHROOT_DIR/usr/share/solvionyx/gtk-4.0/gtk.css" 644
  log "✓ libadwaita recolouring installed (skel + /usr/share)"
else
  log "✗ WARNING: branding/gtk-theme/gtk-4.0/gtk.css not found"
fi

# The Aurora wallpaper set, and the XML that makes it VISIBLE.
#
# gnome-control-center's background panel does not scan a directory -- it reads
# /usr/share/gnome-background-properties/*.xml and shows exactly what those
# declare. Images copied to /usr/share/backgrounds/ and nothing else are on
# disk and invisible, which is why Appearance offered Debian's wallpapers and
# none of ours.
if [ -d "$BRANDING_SRC/wallpapers/aurora" ]; then
  sudo install -d "$CHROOT_DIR/usr/share/backgrounds/solvionyx/aurora"
  _aurora_count=0
  for _w in "$BRANDING_SRC/wallpapers/aurora/"*.png; do
    [ -f "$_w" ] || continue
    sudo install -m 0644 "$_w" \
      "$CHROOT_DIR/usr/share/backgrounds/solvionyx/aurora/$(basename "$_w")"
    _aurora_count=$((_aurora_count + 1))
  done
  [ "$_aurora_count" -gt 0 ] || fail "branding/wallpapers/aurora holds no PNGs"

  # PARSE IT BEFORE INSTALLING IT.
  #
  # gnome-control-center skips a malformed background XML silently -- the
  # wallpapers simply do not appear and nothing says why. This file is also
  # comment-heavy, and XML forbids a double dash inside a comment, so a plain
  # "-----" underline is enough to make the whole list invisible. That
  # happened once already.
  python3 -c "import sys,xml.dom.minidom; xml.dom.minidom.parse(sys.argv[1])" \
    "$BRANDING_SRC/wallpapers/aurora/solvionyx-aurora.xml" \
    || fail "branding/wallpapers/aurora/solvionyx-aurora.xml is not well-formed XML"

  sudo install -d "$CHROOT_DIR/usr/share/gnome-background-properties"
  copy_unix_file "$BRANDING_SRC/wallpapers/aurora/solvionyx-aurora.xml" \
    "$CHROOT_DIR/usr/share/gnome-background-properties/00-solvionyx-aurora.xml" 644

  # Remove Debian's own branded wallpapers from the chooser. Only the
  # debian-* entries: the generic GNOME ones (dune, field, pixels...) carry no
  # third-party branding and taking them away would be removing choice rather
  # than removing someone else's logo.
  sudo rm -f "$CHROOT_DIR/usr/share/gnome-background-properties/debian-"*.xml

  # Every filename the XML names must exist, or Appearance shows a broken
  # tile. Checked here rather than discovered in a screenshot.
  #
  # PARSED, NOT GREPPED. The first version ran
  #     grep -oE '<filename(-dark)?>[^<]+'
  # which matched the words "<filename>" and "<filename-dark>" inside the
  # file's own XML COMMENT explaining the light/dark mechanism, then treated
  # the prose that followed as paths -- reporting "MISSING is", "MISSING the",
  # "MISSING light". It would have failed this build on a correct file, which
  # is the third time in this repo a check has flagged its own documentation.
  # An XML parser cannot make that mistake.
  python3 - "$CHROOT_DIR" <<'PYEOF' || fail "the Aurora background XML names files that were not installed"
import sys, os, xml.etree.ElementTree as ET
root_dir = sys.argv[1]
xml_path = os.path.join(root_dir, "usr/share/gnome-background-properties/00-solvionyx-aurora.xml")
missing = []
for wp in ET.parse(xml_path).getroot().findall("wallpaper"):
    for tag in ("filename", "filename-dark"):
        el = wp.find(tag)
        if el is not None and el.text:
            ref = el.text.strip()
            if not os.path.isfile(os.path.join(root_dir, ref.lstrip("/"))):
                missing.append(ref)
if missing:
    for m in missing:
        print(f"[BUILD] missing wallpaper: {m}")
    raise SystemExit(1)
print("[BUILD] every Aurora wallpaper the XML names is installed")
PYEOF
  log "✓ $_aurora_count Aurora wallpapers installed and listed in Appearance"
else
  log "✗ WARNING: branding/wallpapers/aurora not found"
fi

# The greeter needs its own copy with the scrim already burned in. St cannot
# layer a translucent colour over a background-image on the same actor, and the
# greeter draws no wallpaper behind .login-dialog -- so the first build showed
# a flat dark rectangle where the Aurora background should have been.
[ -f "$CHROOT_DIR/usr/share/backgrounds/solvionyx/solvionyx-aurora-greeter.png" ] \
  || fail "Missing greeter background: branding/wallpapers/solvionyx-aurora-greeter.png"

###############################################################################
# AURORA GTK3 + gnome-shell THEME, ICON THEME
###############################################################################
log "Installing Solvionyx-Aurora GTK3/shell theme and icon theme"
if [ -d "$BRANDING_SRC/gtk-theme/Solvionyx-Aurora" ]; then
  sudo install -d "$CHROOT_DIR/usr/share/themes/Solvionyx-Aurora"
  sudo cp -a "$BRANDING_SRC/gtk-theme/Solvionyx-Aurora/." \
    "$CHROOT_DIR/usr/share/themes/Solvionyx-Aurora/"
  log "✓ Solvionyx-Aurora GTK3 + gnome-shell theme installed"
else
  log "✗ WARNING: $BRANDING_SRC/gtk-theme/Solvionyx-Aurora not found"
fi

# The greeter and lock-screen backgrounds live BESIDE gnome-shell.css, and the
# stylesheet references them with a relative url(). St resolves a relative url
# against the directory of the stylesheet that declared it, which is how every
# shell theme ships artwork; the previous absolute file:// form put the whole
# thing at the mercy of St's URI handling and the login screen rendered a flat
# dark rectangle instead of the Aurora background.
_SHELL_THEME_DIR="$CHROOT_DIR/usr/share/themes/Solvionyx-Aurora/gnome-shell"
for _bg in solvionyx-aurora-greeter.png solvionyx-aurora.png; do
  _bg_src="$BRANDING_SRC/wallpapers/$_bg"
  [ -f "$_bg_src" ] || fail "Missing shell-theme background: branding/wallpapers/$_bg"
  sudo install -m 0644 "$_bg_src" "$_SHELL_THEME_DIR/$_bg"
done
log "✓ greeter/lock backgrounds installed beside gnome-shell.css"

# WITHOUT THIS THE LOGIN SCREEN IS STOCK GNOME, whatever the theme says.
#
# extensionSystem.js decides whether an extension may run in the current
# session mode with
#     sessionModes: meta['session-modes'] ? meta['session-modes'] : ['user']
# and Debian's gnome-shell-extensions ships user-theme's metadata.json with no
# session-modes key at all. So it defaults to ['user'], the greeter runs mode
# 'gdm' (parentMode null), and User Themes -- the ONLY supported way to swap
# gnome-shell's compiled-in stylesheet -- was never enabled there. Every rule
# written for .login-dialog, the glass panel, the entry and the avatar ring
# went nowhere, and the login screen kept #lockDialogGroup's stock #2e3436.
# The solvionyx-greeter extension did load (it declares its own session-modes),
# which is exactly why the branding appeared on an otherwise stock grey screen.
#
# Adding the two modes to that manifest is the whole fix. It is a regular
# package file rather than a conffile, so a gnome-shell-extensions upgrade
# would revert it; the cost of that is the greeter reverting to stock chrome,
# which is cosmetic, and the gate below means the build cannot ship without it.
_UT_META="$CHROOT_DIR/usr/share/gnome-shell/extensions/user-theme@gnome-shell-extensions.gcampax.github.com/metadata.json"
if [ -f "$_UT_META" ]; then
  if ! grep -q '"session-modes"' "$_UT_META"; then
    sudo python3 - "$_UT_META" <<'PYEOF'
import json, sys
path = sys.argv[1]
with open(path) as fh:
    meta = json.load(fh)
meta["session-modes"] = ["user", "gdm", "unlock-dialog"]
with open(path, "w") as fh:
    json.dump(meta, fh, indent=1)
    fh.write("\n")
PYEOF
  fi
  grep -q '"gdm"' "$_UT_META" ||     fail "user-theme metadata.json still does not allow the gdm session mode -- the login screen would ship unthemed"
  grep -q '"unlock-dialog"' "$_UT_META" ||     fail "user-theme metadata.json still does not allow the unlock-dialog session mode -- the lock screen would ship unthemed"
  log "✓ User Themes enabled for gdm + unlock-dialog (login and lock screens)"
else
  fail "user-theme extension not installed -- the Aurora shell theme has no way to load"
fi

if [ -d "$BRANDING_SRC/icon-theme/Solvionyx-Aurora" ]; then
  sudo install -d "$CHROOT_DIR/usr/share/icons/Solvionyx-Aurora"
  sudo cp -a "$BRANDING_SRC/icon-theme/Solvionyx-Aurora/." \
    "$CHROOT_DIR/usr/share/icons/Solvionyx-Aurora/"
  log "✓ Solvionyx-Aurora icon theme installed (extends Papirus)"
else
  log "✗ WARNING: $BRANDING_SRC/icon-theme/Solvionyx-Aurora not found"
fi

###############################################################################
# SOLVIONYX GNOME SHELL EXTENSIONS (widgets dashboard)
###############################################################################
if [ "$EDITION" = "gnome" ]; then
  log "Installing Solvionyx GNOME Shell extensions"
  for _ext in solvionyx-dashboard@solviony.com solvionyx-greeter@solviony.com \
             solvionyx-desktop@solviony.com; do
    _src="$REPO_ROOT/gnome-extensions/$_ext"
    [ -d "$_src" ] || fail "Missing shell extension: gnome-extensions/$_ext"
    _dst="$CHROOT_DIR/usr/share/gnome-shell/extensions/$_ext"
    sudo install -d "$_dst"
    sudo cp -a "$_src/." "$_dst/"
    # Strip macOS AppleDouble siblings. They appear whenever this tree has
    # been through a plain tar on a Mac, and gnome-shell would try to read
    # ._metadata.json as an extension manifest.
    sudo find "$_dst" -name '._*' -delete
    # metadata.json must declare the shell-version this image actually runs, or
    # gnome-shell silently refuses to load the extension -- no error anywhere
    # the user would see, the widgets just never appear. Read the version
    # straight out of the chroot's dpkg status (no chroot call needed) and
    # fail the build on a mismatch rather than shipping a dead extension.
    _shellver="$(sudo awk '/^Package: gnome-shell$/{f=1} f&&/^Version: /{print $2; exit}' \
      "$CHROOT_DIR/var/lib/dpkg/status" | sed 's/^[0-9]*://' | cut -d. -f1)"
    [ -n "$_shellver" ] || fail "Could not determine gnome-shell version in the chroot"
    grep -q "\"$_shellver\"" "$_src/metadata.json" || \
      fail "$_ext declares no support for GNOME Shell $_shellver (see its metadata.json)"
    log "  installed $_ext (GNOME Shell $_shellver)"
  done
fi

if [ "$EDITION" = "gnome" ]; then
  sudo install -d "$CHROOT_DIR/usr/share/glib-2.0/schemas"
  sudo cp "$BRANDING_SRC/gnome/"*.override "$CHROOT_DIR/usr/share/glib-2.0/schemas/" 2>/dev/null || true
  chroot_sh <<'EOF'
set -e
glib-compile-schemas /usr/share/glib-2.0/schemas >/dev/null 2>&1 || true
gtk-update-icon-cache -f /usr/share/icons/hicolor >/dev/null 2>&1 || true
gtk-update-icon-cache -f /usr/share/icons/Solvionyx-Aurora >/dev/null 2>&1 || true

# Each extension carries its own schemas/ dir. extensionUtils.getSettings()
# reads it directly when it exists, but only if it has been compiled --
# an uncompiled schemas/ dir makes getSettings() throw and the extension
# fails to enable.
for d in /usr/share/gnome-shell/extensions/*/schemas; do
  [ -d "$d" ] || continue
  ls "$d"/*.gschema.xml >/dev/null 2>&1 || continue
  glib-compile-schemas "$d" || exit 1
done
EOF

  # Parse every shell stylesheet we ship with St's own CSS engine and fail the
  # build on a syntax error.
  #
  # St does not reject a broken stylesheet -- it logs
  #   St-WARNING **: Error parsing stylesheet '<file>'; errcode:15
  # and carries on with whatever rules it managed to read, so a typo costs you
  # a silently unstyled desktop and nothing else. The only reliable signal is
  # that warning on stderr, which is what this greps for.
  #
  # St has no standalone libst-1.0.so on Debian (it is linked into
  # libgnome-shell.so), so that library has to be preloaded to get St types
  # into a plain gjs process.
  # Lint extensions against the real St/Clutter API before anything else.
  # `this.content = new St.BoxLayout(...)` shipped once: Clutter.Actor already
  # owns a `content` property of type ClutterContent, so the assignment threw,
  # every dashboard card failed to construct, and the sheet opened empty with
  # the failure buried in the journal.
  log "Linting shell extensions against the St/Clutter API"
  copy_unix_file "$REPO_ROOT/build/check_shell_extensions.sh" \
    "$CHROOT_DIR/tmp/check_shell_extensions.sh" 755
  chroot_sh <<'EOF'
set -e
bash /tmp/check_shell_extensions.sh /usr/share/gnome-shell/extensions
rm -f /tmp/check_shell_extensions.sh
EOF

  log "Validating shell stylesheets with St's CSS parser"
  chroot_sh <<'EOF'
set -e
STYLES=""
for f in /usr/share/themes/Solvionyx-Aurora/gnome-shell/gnome-shell.css \
         /usr/share/gnome-shell/extensions/*/stylesheet.css; do
  [ -f "$f" ] && STYLES="$STYLES $f"
done
[ -n "$STYLES" ] || { echo "[ERROR] no shell stylesheets found to validate"; exit 1; }

rc=0
for f in $STYLES; do
  # `|| true`: a non-zero gjs exit must not trip `set -e` before the output
  # has been inspected -- the output is the whole point of the check.
  out="$(GI_TYPELIB_PATH=/usr/lib/gnome-shell:/usr/lib/x86_64-linux-gnu/mutter-11 \
         LD_PRELOAD=/usr/lib/gnome-shell/libgnome-shell.so \
         gjs -c "const {St, Gio} = imports.gi;
                 new St.Theme({ application_stylesheet: Gio.File.new_for_path('$f') });" 2>&1 || true)"
  if printf '%s' "$out" | grep -qi 'parsing error\|St-WARNING'; then
    echo "[ERROR] stylesheet does not parse: $f"
    printf '%s\n' "$out" | sed 's/^/    /'
    rc=1
  else
    echo "  stylesheet OK: $f"
  fi
done
exit $rc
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
# The theme directory copied above already brings its own background.png.
# This step used to overwrite it with $BRANDING_SRC/grub/background.png, which
# is not an image at all -- it is a 109-byte ASCII file listing three other
# filenames. theme.txt asks for background.png as `desktop-image`, so GRUB was
# being handed a text file and drew no background.
#
# Use the Aurora wallpaper instead: it is a real 3840x2160 landscape PNG,
# whereas the theme's own background.png is 1024x1536 portrait and would be
# distorted on any normal screen. Fail loudly rather than silently shipping an
# unreadable menu.
_GRUB_BG_DEST="$CHROOT_DIR/usr/share/grub/themes/Solvionyx-Aurora/background.png"
if [ -f "$AURORA_WALL" ]; then
  sudo install -m 0644 "$AURORA_WALL" "$_GRUB_BG_DEST"
  log "✓ GRUB background set from the Aurora wallpaper"
fi
# Whatever ended up there, it has to actually be an image.
if ! file -b "$_GRUB_BG_DEST" 2>/dev/null | grep -qi 'image data'; then
  fail "GRUB background is not an image: $(file -b "$_GRUB_BG_DEST" 2>/dev/null)"
fi
# Write /etc/default/grub with Solvionyx theme
sudo tee "$CHROOT_DIR/etc/default/grub" >/dev/null <<'GRUBEOF'
GRUB_DEFAULT=0
GRUB_TIMEOUT=5
GRUB_DISTRIBUTOR="Solvionyx OS"
GRUB_CMDLINE_LINUX_DEFAULT="quiet splash"
GRUB_CMDLINE_LINUX=""
GRUB_TERMINAL_OUTPUT="gfxterm"
GRUB_GFXMODE="1920x1080,1280x720,auto"
GRUB_THEME="/usr/share/grub/themes/Solvionyx-Aurora/theme.txt"
GRUB_BACKGROUND="/usr/share/grub/themes/Solvionyx-Aurora/background.png"
GRUB_DISABLE_RECOVERY="false"
GRUBEOF
log "✓ GRUB theme configured"

###############################################################################
# CURSOR THEME
###############################################################################
# icon-theme and gtk-theme are set once, in 01-solvionyx-ux.gschema.override
# ('Solvionyx-Aurora', which itself inherits Papirus -- see
# branding/icon-theme/Solvionyx-Aurora/index.theme). This file used to also
# set icon-theme='Papirus-Dark' and gtk-theme='Adwaita-dark' here, which
# silently fought that key (and, per design/AURORA-DESIGN.md, fought the
# signed-off light-theme decision too, since there's no dark-mode reference
# art to justify Adwaita-dark). Keeping this file only for the one key nothing
# else sets.
log "Setting cursor theme"
if [ "$EDITION" = "gnome" ]; then
  sudo tee "$CHROOT_DIR/usr/share/glib-2.0/schemas/02-solvionyx-icons.gschema.override" >/dev/null <<'ICONEOF'
[org.gnome.desktop.interface]
cursor-theme='Adwaita'
ICONEOF
  chroot_sh <<'EOF'
glib-compile-schemas /usr/share/glib-2.0/schemas >/dev/null 2>&1 || true
EOF
  log "✓ Cursor theme set"
fi

###############################################################################
# FONTS — Inter + Noto as system default
###############################################################################
log "Setting Inter as default system font"
if [ "$EDITION" = "gnome" ]; then
  # Debian's desktop-base ships 10_desktop-base.gschema.override, which sets the
# stock Debian wallpaper as the SCHEMA DEFAULT. Override files are applied in
# lexical order, so this must sort after "10_" to win. (The dconf local db set
# above already outranks schema defaults, but this covers anything reading the
# schema default directly, and makes the intent explicit rather than implicit.)
# NOTE: quoted heredoc and a literal path on purpose -- $AURORA_BG is not
# defined until much later in this script, so an expanding heredoc here would
# silently write picture-uri='file://' and leave a blank desktop.
sudo tee "$CHROOT_DIR/usr/share/glib-2.0/schemas/90-solvionyx-background.gschema.override" >/dev/null <<'BGEOF'
[org.gnome.desktop.background]
picture-uri='file:///usr/share/backgrounds/solvionyx/solvionyx-aurora.png'
picture-uri-dark='file:///usr/share/backgrounds/solvionyx/solvionyx-aurora.png'
primary-color='#0a1a26'
secondary-color='#061019'
picture-options='zoom'

[org.gnome.desktop.screensaver]
picture-uri='file:///usr/share/backgrounds/solvionyx/solvionyx-aurora.png'
primary-color='#0a1a26'
BGEOF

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

# neofetch's ascii_distro="auto" matches against its own built-in distro
# database by /etc/os-release ID -- "solvionyx" isn't in it, so "auto" was
# silently falling back to a generic/unknown logo. Ship a real wordmark and
# point at it directly instead.
sudo tee "$CHROOT_DIR/etc/neofetch/solvionyx-ascii.txt" >/dev/null <<'ASCIIEOF'
${c1}   _____       _       _
${c1}  / ____|     | |     (_)
${c1} | (___   ___ | |_   ___  ___  _ __  _   ___  __
${c1}  \___ \ / _ \| \ \ / / |/ _ \| '_ \| | | \ \/ /
${c1}  ____) | (_) | |\ V /| | (_) | | | | |_| |>  <
${c1} |_____/ \___/|_| \_/ |_|\___/|_| |_|\__, /_/\_\
${c2}                                       __/ |
${c2}                        Aurora        |___/
ASCIIEOF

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
ascii_distro="/etc/neofetch/solvionyx-ascii.txt"
colors=(33 45 1 8 8 6)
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
  AURORA_BG="/usr/share/backgrounds/solvionyx/solvionyx-aurora.png"
  LOGO="/usr/share/pixmaps/solvionyx.png"

  sudo tee "$CHROOT_DIR/etc/environment" >/dev/null <<EOF
AURORA_BG=$AURORA_BG
SOLVIONYX_LOGO=$LOGO
EOF

  # IMPORTANT: pass vars into env -i chroot
  chroot_sh AURORA_BG="$AURORA_BG" SOLVIONYX_LOGO="$LOGO" <<'EOF'
set -e

AURORA_BG="${AURORA_BG:-/usr/share/backgrounds/solvionyx/solvionyx-aurora.png}"
LOGO="${SOLVIONYX_LOGO:-/usr/share/pixmaps/solvionyx.png}"

if [ ! -f "$AURORA_BG" ]; then
  ALT="$(ls /usr/share/backgrounds/solvionyx/* 2>/dev/null | head -n1 || true)"
  [ -n "$ALT" ] && AURORA_BG="$ALT"
fi

# WITHOUT THIS FILE EVERYTHING IN gdm.d IS IGNORED.
# dconf only reads a system database if a profile names it. Debian ships
# /etc/dconf/profile/user but NO /etc/dconf/profile/gdm, so every key written
# to /etc/dconf/db/gdm.d -- including the login-screen logo -- was silently
# discarded and Debian's own vendor logo kept showing on the greeter.
mkdir -p /etc/dconf/profile
cat > /etc/dconf/profile/gdm <<'GDMPROF'
user-db:user
system-db:gdm
GDMPROF

mkdir -p /etc/dconf/db/gdm.d

cat > /etc/dconf/db/gdm.d/02-solvionyx-visuals <<EOL
[org/gnome/login-screen]
logo='$LOGO'
disable-user-list=false

[org/gnome/desktop/background]
picture-uri='file://$AURORA_BG'
picture-uri-dark='file://$AURORA_BG'
# 'zoom' fills the screen preserving aspect ratio -- correct at 1080p, 1440p
# and 4K. 'stretched' would distort the mark in the wallpaper. This is the
# greeter's background; .login-dialog only lays a dark scrim over it.
picture-options='zoom'
primary-color='#061522'
secondary-color='#082B44'
EOL

# GDM's greeter is its own gnome-shell process with its own dconf profile --
# it does not inherit the local.d keys set for real user sessions, so the
# shell theme (User Themes extension, see 01-solvionyx-ux.gschema.override)
# has to be enabled here too or the login screen keeps GNOME's stock chrome.
cat > /etc/dconf/db/gdm.d/03-solvionyx-shell-theme <<EOL
# solvionyx-greeter is the Aurora branding overlay for the login screen: the
# top-left lockup, the Create/Connect/Accelerate block, the labelled power
# controls and the footer. Those positions come from LoginDialog's own
# vfunc_allocate in JS, so CSS cannot produce them -- everything that IS
# reachable from CSS lives in the Solvionyx-Aurora theme instead.
#
# It is decorative: it adds actors, routes power through GNOME's own
# SystemActions, and never touches PAM, the user verifier, the user list,
# session selection, accessibility or keyboard layout.
#
# Locked out? Run `solvionyx-greeter-rollback` from a TTY. It rewrites this
# file (--overlay drops just the branding, --theme drops the CSS too,
# --restore puts both back) and re-runs dconf update.
[org/gnome/shell]
enabled-extensions=['user-theme@gnome-shell-extensions.gcampax.github.com', 'solvionyx-greeter@solviony.com']
disable-user-extensions=false

[org/gnome/shell/extensions/user-theme]
name='Solvionyx-Aurora'

[org/gnome/desktop/interface]
gtk-theme='Solvionyx-Aurora'
icon-theme='Solvionyx-Aurora'
EOL

# /etc/gdm3/greeter.dconf-defaults ships
#   logo='/usr/share/images/vendor-logos/logo-text-version-64.png'
# which is Debian's. Point it at ours, and replace the vendor-logo files
# themselves so anything else reading that path gets Solvionyx too.
if [ -f /etc/gdm3/greeter.dconf-defaults ]; then
  sed -i "s|^#*logo=.*|logo='/usr/share/pixmaps/solvionyx.png'|" /etc/gdm3/greeter.dconf-defaults
  grep -q "^logo='/usr/share/pixmaps/solvionyx.png'" /etc/gdm3/greeter.dconf-defaults || \
    printf "\nlogo='/usr/share/pixmaps/solvionyx.png'\n" >> /etc/gdm3/greeter.dconf-defaults
fi
if [ -d /usr/share/images/vendor-logos ] && [ -f /usr/share/pixmaps/solvionyx.png ]; then
  for _v in /usr/share/images/vendor-logos/*; do
    [ -f "$_v" ] && cp -f /usr/share/pixmaps/solvionyx.png "$_v" 2>/dev/null || true
  done
fi

dconf update || true

# NOTE: earlier revisions wrote /etc/gnome-shell/solvionyx-gdm.css here (and
# again, with a different palette, further down). Nothing ever read that file:
# gnome-shell does not scan /etc/gnome-shell for stylesheets, and the greeter
# gets its theme from the User Themes extension via the gdm.d keys above. The
# logo half could not have worked either -- St's CSS engine has no ::before or
# `content` support. All of that styling now lives in the real theme file,
# branding/gtk-theme/Solvionyx-Aurora/gnome-shell/gnome-shell.css, and the
# greeter logo comes from org.gnome.login-screen's `logo` key.

# WITHOUT THIS FILE NOTHING IN local.d IS EVER READ.
# dconf only consults a system database if the user profile names it. Debian
# ships no /etc/dconf/profile/user, so every key this builder wrote to
# /etc/dconf/db/local.d -- wallpaper, AppStream feed, dock layout -- was
# silently ignored and Debian's desktop-base default won. That is why the
# installed system still showed the Debian wallpaper.
mkdir -p /etc/dconf/profile
cat > /etc/dconf/profile/user <<'EOL'
user-db:user
system-db:local
EOL

mkdir -p /etc/dconf/db/local.d
cat > /etc/dconf/db/local.d/02-solvionyx-desktop <<EOL
[org/gnome/desktop/background]
picture-uri='file://$AURORA_BG'
picture-uri-dark='file://$AURORA_BG'
primary-color='#1D6CA7'
secondary-color='#3E90BD'
picture-options='zoom'

[org/gnome/desktop/screensaver]
picture-uri='file://$AURORA_BG'
primary-color='#1D6CA7'
EOL

# Dock / panel styling -- a floating, centred, translucent dock rather than
# GNOME's stock edge-to-edge dash.
cat > /etc/dconf/db/local.d/04-solvionyx-dock <<'EOL'
# Dock per design/AURORA-DESIGN.md Sec 5: bottom, floating, ALWAYS VISIBLE.
#
# An earlier revision of this file set autohide/intellihide true. The signed-off
# spec is explicit that the dock never hides ("No still shows it hidden or
# partially retracted"), so that was wrong and is corrected here.
#
# The concept shows TWO separate pill containers (clock/weather left, apps
# right). Dash-to-Dock is a single continuous bar by design and cannot cheaply
# be split, so this is the faithful-but-achievable single-bar version, as
# AURORA-DESIGN.md itself proposes. The two-segment split stays a known gap.
[org/gnome/shell/extensions/dash-to-dock]
dock-position='BOTTOM'
extend-height=false
dock-fixed=true
autohide=false
intellihide=false
require-pressure-to-show=false

# 48px per the Dock concept's own "Icon Size ... 48 px" setting, up from 40.
dash-max-icon-size=48
icon-size-fixed=true

# Glass: Aurora surface-raised at reduced opacity.
#
# Dash-to-Dock paints the dash background from JS (theming.js applies an
# inline background-color), so an inline style always beats anything the
# shell theme CSS says. The colour therefore has to be set here, via
# custom-background-color, not in gnome-shell.css.
#
# min-alpha/max-alpha only apply to transparency-mode='DYNAMIC'; with FIXED
# the single background-opacity value is used, so they are not set.
transparency-mode='FIXED'
background-opacity=0.35
custom-background-color=true
background-color='#F5FAFC'
apply-custom-theme=false
apply-glossy-effect=false
custom-theme-shrink=true
force-straight-corner=false

# Running-app dots in the Aurora accent.
custom-theme-customize-running-dots=true
custom-theme-running-dots-color='#2F8FE0'

# Layout per design/AURORA-DESIGN.md Sec 5 and the Dock concept:
#   [ launcher ] | apps with running dots | [ trash ]
# show-apps-at-top puts the application launcher at the START of a bottom
# dock, which is where the concept shows it. Trash is at the far end. Mounts
# stay off -- the concept has no removable-media slot and they would push the
# trash around as drives come and go.
show-apps-at-top=true
show-show-apps-button=true
show-trash=true
show-mounts=false
running-indicator-style='DOTS'
click-action='minimize-or-previews'
scroll-action='cycle-windows'
multi-monitor=true
isolate-workspaces=false
EOL

# Milestone 4, Task 2: register the public, unauthenticated Solviony Labs
# AppStream feed so its apps show up in GNOME Software with no plugin.
cat > /etc/dconf/db/local.d/00-solviony-appstream <<EOL
[org/gnome/software]
external-appstream-urls=['https://solviony.com/labs/appstream.xml']
EOL

# Terminal in Aurora colours.
#
# gnome-terminal is GTK3, so the Solvionyx-Aurora GTK theme already reaches
# its header bar and menus -- but NOT the terminal surface itself. VTE draws
# that from the profile's own colour keys, and with use-theme-colors=true
# (the default) it takes GTK's plain background and foreground, which is why
# the terminal stayed a stock grey-on-white box on an otherwise Aurora
# desktop.
#
# b1dcc9dd-5262-4d8d-a863-c897e6d979b9 is not a value invented here: it is the
# UUID gnome-terminal's own ProfilesList schema ships as both `list` and
# `default`, confirmed by reading it back out of this chroot. Writing defaults
# for it means a fresh user gets Aurora colours and can still change or replace
# the profile afterwards -- these are dconf DEFAULTS, not locks.
cat > /etc/dconf/db/local.d/05-solvionyx-terminal <<'EOL'
[org/gnome/terminal/legacy]
theme-variant='system'
default-show-menubar=false

[org/gnome/terminal/legacy/profiles:/:b1dcc9dd-5262-4d8d-a863-c897e6d979b9]
visible-name='Solvionyx Aurora'
use-theme-colors=false
background-color='#061522'
foreground-color='#E3EDF3'
bold-color-same-as-fg=true
cursor-colors-set=true
cursor-background-color='#10BFFF'
cursor-foreground-color='#061522'
highlight-colors-set=true
highlight-background-color='#2F8FE0'
highlight-foreground-color='#FFFFFF'
palette=['#0B1B27', '#E0503A', '#3FC97A', '#E0A23A', '#2F8FE0', '#7505E5', '#10BFFF', '#C7D6E0', '#4A5C68', '#FF7A63', '#6FE3A4', '#FFC46B', '#5FB0F0', '#A46BFF', '#75CEEC', '#F5FAFC']
cursor-shape='block'
scrollbar-policy='automatic'
audible-bell=false
EOL

dconf update || true

# Let unattended-upgrades apply Solvionyx's own updates. Debian's default
# Origins-Pattern allows only Debian archives, so without this the timer runs,
# Debian security updates apply, and Solvionyx updates sit unapplied forever.
# See branding/apt/51solvionyx-unattended for the full reasoning.

# READ IT BACK. dconf has no schema knowledge: it compiles whatever keyfile it
# is given, so a mistyped group path -- and the terminal profile path is
# "profiles:/:<uuid>", which is easy to get wrong -- produces a database full
# of keys nothing will ever read, with no error anywhere. gsettings DOES know
# the schemas, so asking it is the only way to find out whether any of this
# landed.
_TERM_PROFILE="org.gnome.Terminal.Legacy.Profile:/org/gnome/terminal/legacy/profiles:/:b1dcc9dd-5262-4d8d-a863-c897e6d979b9/"
_got="$(gsettings get "$_TERM_PROFILE" background-color 2>/dev/null || true)"
if [ "$_got" != "'#061522'" ]; then
  echo "[BUILD] FATAL: terminal Aurora colours did not reach dconf (background-color=$_got)"
  exit 1
fi
_got="$(gsettings get org.gnome.shell.extensions.dash-to-dock background-color 2>/dev/null || true)"
if [ "$_got" != "'#F5FAFC'" ]; then
  echo "[BUILD] FATAL: dock Aurora colour did not reach dconf (background-color=$_got)"
  exit 1
fi
echo "[BUILD] dconf desktop defaults verified (terminal + dock)"
EOF
fi

###############################################################################
# GAMING EDITION (Milestone 6) -- gated behind GAMING=1, base ISO unaffected
###############################################################################
if [ "$GAMING" = "1" ]; then
  log "Gaming Edition: enabling i386 and installing gaming packages"

  # Steam requires i386. The Wine section above already enables it for every
  # edition, so this is now just a safety net for a build that somehow skipped
  # that -- adding an architecture twice is harmless.
  if ! sudo chroot "$CHROOT_DIR" dpkg --print-foreign-architectures | grep -q i386; then
    sudo chroot "$CHROOT_DIR" dpkg --add-architecture i386
    sudo chroot "$CHROOT_DIR" /bin/bash -c "DEBIAN_FRONTEND=noninteractive apt-get update" \
      || fail "apt-get update failed after enabling i386"
  fi

  # main contrib non-free non-free-firmware are already all enabled in
  # sources.list (set earlier in this script) -- steam-installer (contrib)
  # needs no sources.list change, confirmed before writing this block.
  # ONE DEFINITION OF "GAMING EDITION", NOT TWO.
  #
  # This used to list the gaming packages inline, which meant the ISO and
  # `apt install solvionyx-gaming` could drift apart silently -- and, worse,
  # that an already-installed machine could never become a gaming machine at
  # all, because the entire milestone lived inside this if-block. The package
  # now carries the dependency list, the sysctl, the GameMode and MangoHud
  # defaults and the readiness check; this just installs it.
  #
  # The .deb is installed later by the package-managed block near the end of
  # this script, along with every other solvionyx-* package. What is needed
  # HERE is only what apt must fetch from Debian, so that the offline-built
  # image is complete.
  sudo chroot "$CHROOT_DIR" /bin/bash -c "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    steam-installer \
    obs-studio \
    gamemode \
    mangohud \
    vulkan-tools \
    mesa-va-drivers mesa-vdpau-drivers mesa-utils \
    protontricks \
    lutris \
    goverlay \
    mesa-vulkan-drivers:i386 libgl1-mesa-dri:i386 \
    2>&1" || fail "Gaming Edition package install failed"

  # NVIDIA: deliberately NOT baked into the image. nvidia-kernel-dkms
  # compiles kernel modules against the *running* kernel at install time --
  # that doesn't work cleanly inside an offline chroot build for a live
  # ISO (there is no "running kernel" until the ISO actually boots).
  # Discussed with the user; documented as a one-time post-boot step
  # instead of fighting DKMS-in-chroot-build. AMD/Intel already work via
  # the Mesa packages above (mesa-vulkan-drivers, already in the base
  # package list) plus their :i386 counterparts just installed.
  # Copied from the repo file, not written inline: an inline duplicate here
  # drifted from gaming/README (the same file solvionyx-gaming.deb installs
  # to this exact path) and the mismatch was only caught by the parity gate
  # below at build time, on a real build. One source of truth, per the same
  # reasoning as the package itself (see the "ONE DEFINITION OF GAMING
  # EDITION" comment above).
  sudo install -d "$CHROOT_DIR/usr/share/doc/solvionyx-gaming"
  sudo install -m 644 "$REPO_ROOT/gaming/README" \
    "$CHROOT_DIR/usr/share/doc/solvionyx-gaming/README"
  log "✓ Gaming Edition README installed at /usr/share/doc/solvionyx-gaming/README"

  # The sysctl tweaks (vm.max_map_count, fs.inotify.max_user_watches) ship in
  # gaming/99-solvionyx-gaming.conf, installed by solvionyx-gaming.deb via the
  # package-managed block below -- not written inline here. An earlier inline
  # copy at etc/sysctl.d/80-solvionyx-gaming.conf duplicated only the first
  # value, under a different filename that the parity gate never sees because
  # dpkg only compares paths it actually owns. Same class of drift as the
  # README fix above; fixed the same way, by deleting the duplicate rather
  # than hand-syncing text that will just drift again.

  log "✓ Gaming Edition packages installed: steam-installer, obs-studio, gamemode, mangohud, i386 Mesa"
fi

# MUST STAY ABOVE "MAKE THE IMAGE PACKAGE-MANAGED", BELOW.
#
# This block used to sit near the end of the script, after that one. It looked
# harmless -- both are self-contained, neither reads the other's output -- but
# solvionyx-gaming.deb's control file HARD-DEPENDS on steam-installer,
# obs-studio, gamemode, mangohud, vulkan-tools, protontricks, lutris and
# goverlay, and dpkg -i does not resolve Depends from apt. With this block
# after the .deb install, apt had never heard of any of those packages (i386
# not yet added, nothing fetched), so `apt-get --fix-broken install`'s only
# available fix was to REMOVE solvionyx-gaming -- silently, on every single
# GAMING=1 build, confirmed by an actual build run. Fetch the dependencies
# with apt FIRST, then let dpkg configure the package that needs them.
###############################################################################
# MAKE THE IMAGE PACKAGE-MANAGED
###############################################################################
# WHY THIS BLOCK EXISTS
# ---------------------
# Every Solvionyx file installed above was COPIED into the chroot, which means
# it belongs to no package. Files like that are invisible to apt: `apt upgrade`
# has nothing to upgrade and GNOME Software has nothing to offer, so the only
# way to ship a fix was to rebuild the ISO and reinstall the machine.
#
# Installing the same content as packages here takes ownership of those exact
# paths. That -- not any new client code -- is what lets a fix reach an
# already-installed machine through apt, GNOME Software, or the update agent
# this image already ships.
#
# It runs AFTER the copy blocks on purpose. dpkg overwrites an unowned file
# without complaint (it refuses only when the file belongs to a DIFFERENT
# package), so the packages land on top of identical content and the only
# thing that changes is who owns it. Nothing above had to be rewritten, and a
# failure here cannot leave the image missing files.
#
# It CAN leave it half-configured, which is genuinely dangerous: solvionyx-shell
# adds a dpkg diversion for User Themes' metadata.json in preinst and writes the
# replacement in postinst. Unpacked-but-not-configured means the original is
# diverted away and no replacement exists -- User Themes would fail to load and
# the desktop would lose its theme everywhere. So the gates below exit 1 rather
# than warn.
if ls "$REPO_ROOT/packaging/out/"*.deb >/dev/null 2>&1; then
  log "Installing Solvionyx components as packages"
  sudo install -d "$CHROOT_DIR/tmp/solvionyx-pkgs"
  _SOLVIONYX_PKGS=""
  for _deb in "$REPO_ROOT/packaging/out/"*.deb; do
    sudo install -m 0644 "$_deb" "$CHROOT_DIR/tmp/solvionyx-pkgs/$(basename "$_deb")"
    # name_version_arch.deb -> name. Derived rather than hardcoded so building
    # a subset (build-packages.sh solvionyx-ai) does not fail verification for
    # seven packages nobody asked for.
    _SOLVIONYX_PKGS="$_SOLVIONYX_PKGS $(basename "$_deb" | cut -d_ -f1)"
  done
  chroot_sh SOLVIONYX_PKGS="$_SOLVIONYX_PKGS" <<'EOFPKG'
set -e
export DEBIAN_FRONTEND=noninteractive

# Record what is on disk at every path the packages are about to own, so the
# install can be compared against it.
#
# WHY THIS GATE EXISTS
# --------------------
# The packages are installed ON TOP of files the builder already copied in.
# When the two disagree, the package silently wins and the difference is
# invisible -- which is exactly what happened twice while this was being
# written: the packaged autostart entry had lost X-GNOME-Autostart-Delay and
# OnlyShowIn, and solvy-tray.desktop was going to land in
# /usr/share/applications instead of /etc/xdg/autostart, which would have put
# a NoDisplay entry in the app grid and stopped the tray from ever starting.
#
# Neither would have produced an error. Both would have shipped.
#
# A path that does not exist beforehand is fine -- that is a genuinely new
# file. A path whose CONTENT changes means the builder and packaging/ disagree
# about what Solvionyx ships, and one of them is wrong.
mkdir -p /tmp/solvionyx-parity
: > /tmp/solvionyx-parity/before
for _deb in /tmp/solvionyx-pkgs/*.deb; do
  dpkg-deb -c "$_deb" | awk '$1 !~ /^d/ { print $NF }' | sed 's|^\./|/|'
done | sort -u > /tmp/solvionyx-parity/paths
while IFS= read -r _p; do
  [ -f "$_p" ] || continue
  printf '%s  %s\n' "$(md5sum < "$_p" | cut -d' ' -f1)" "$_p" \
    >> /tmp/solvionyx-parity/before
done < /tmp/solvionyx-parity/paths
echo "[BUILD] parity: $(wc -l < /tmp/solvionyx-parity/before) existing file(s) will be taken over by packages"

# --force-confnew: a fresh chroot has no administrator edit to a Solvionyx
# conffile to preserve, and an open conffile prompt would hang the build.
dpkg -i --force-confnew /tmp/solvionyx-pkgs/*.deb || {
  echo "[BUILD] dpkg reported unmet dependencies; resolving with apt"
  apt-get -y -o Dpkg::Options::=--force-confnew --fix-broken install
}
rm -rf /tmp/solvionyx-pkgs

# Compare. Anything whose content changed is a disagreement between the
# builder's copy blocks and packaging/build-packages.sh.
_diff=0
while IFS= read -r _line; do
  _was="${_line%%  *}"
  _p="${_line#*  }"
  [ -f "$_p" ] || { echo "[BUILD] parity: package REMOVED $_p"; _diff=1; continue; }
  _now="$(md5sum < "$_p" | cut -d' ' -f1)"
  if [ "$_was" != "$_now" ]; then
    echo "[BUILD] parity: CONTENT DIFFERS $_p"
    echo "[BUILD]         builder wrote md5 $_was"
    echo "[BUILD]         package  wrote md5 $_now"
    _diff=1
  fi
done < /tmp/solvionyx-parity/before
rm -rf /tmp/solvionyx-parity
if [ "$_diff" -ne 0 ]; then
  echo "[BUILD] FATAL: builder_v6_ultra.sh and packaging/build-packages.sh disagree"
  echo "[BUILD]        about what Solvionyx ships. The package silently wins at"
  echo "[BUILD]        install time, so this is a shipped regression, not a warning."
  echo "[BUILD]        Make the two agree (the package is the source of truth)."
  exit 1
fi
echo "[BUILD] parity: builder and packages agree on every shared file"

# Every package must be "ii" -- installed AND configured, not merely unpacked.
_bad=0
for _p in $SOLVIONYX_PKGS; do
  _st="$(dpkg-query -W -f='${db:Status-Abbrev}' "$_p" 2>/dev/null | tr -d ' ')"
  if [ "$_st" != "ii" ]; then
    echo "[BUILD] FATAL: $_p is '$_st', not 'ii' (installed and configured)"
    _bad=1
  fi
done
[ "$_bad" -eq 0 ] || exit 1

# The diversion specifically: a diverted-away original with no replacement is
# the one way this block could make the desktop worse than not running at all.
_UT=/usr/share/gnome-shell/extensions/user-theme@gnome-shell-extensions.gcampax.github.com/metadata.json
[ -s "$_UT" ] || {
  echo "[BUILD] FATAL: User Themes metadata.json is missing -- the diversion left nothing behind"
  exit 1; }
grep -q '"gdm"' "$_UT" || {
  echo "[BUILD] FATAL: User Themes metadata.json has no gdm session mode -- the login screen would be unthemed"
  exit 1; }
grep -q '"unlock-dialog"' "$_UT" || {
  echo "[BUILD] FATAL: User Themes metadata.json has no unlock-dialog session mode"
  exit 1; }

# The apt source is what turns all of the above into something upgradable.
# Signed-By scopes its key to this repository alone; a key in apt's global
# trusted set could vouch for Debian's archive too.
[ -f /etc/apt/sources.list.d/solvionyx.sources ] || {
  echo "[BUILD] FATAL: no /etc/apt/sources.list.d/solvionyx.sources -- this image"
  echo "[BUILD]        could never receive a Solvionyx update."
  exit 1; }

# An apt source whose Release file 404s is not inert: apt treats it as an
# error, so EVERY apt-get update on the machine fails. That broke this build
# once, at the unrelated i386/Wine step, and would have shown the user a
# permanent red error in Software Updates. build-packages.sh probes the URL and
# ships the source disabled when the repository is not answering yet, so say
# plainly which state this image is in rather than leaving it to be discovered.
if grep -q '^Enabled: no' /etc/apt/sources.list.d/solvionyx.sources; then
  echo "[BUILD] NOTE: the Solvionyx apt source is DISABLED in this image."
  echo "[BUILD]       The repository was not answering when the packages were built."
  echo "[BUILD]       Publish it (packaging/publish-repo.sh), rebuild"
  echo "[BUILD]       solvionyx-keyring, and updates turn on with no other change."
else
  echo "[BUILD] The Solvionyx apt source is enabled -- this image can be updated."
fi

echo "[BUILD] Solvionyx components are dpkg-owned:"
for _p in $SOLVIONYX_PKGS; do
  echo "    $_p $(dpkg-query -W -f='${Version}' "$_p")"
done
echo "[BUILD] Solvionyx repository wired in:"
sed 's/^/    /' /etc/apt/sources.list.d/solvionyx.sources
EOFPKG
else
  # Not fatal. An image without this is exactly what every image before it was:
  # updatable for Debian's packages, not for Solvionyx's own. Saying so beats
  # failing a 45-minute build over a missing optional artefact.
  log "✗ NOTE: packaging/out/ holds no .deb files -- this image will NOT receive"
  log "        Solvionyx updates through Software Updates."
  log "        Build them with: bash packaging/build-packages.sh"
fi

###############################################################################
# SOLVIONYX FILES
###############################################################################
# A real GTK 3 file manager, for the same reason the App Store is a real
# application: Nautilus is libadwaita and ignores GTK themes outright.
# Recolouring (gtk-4.0/gtk.css) reaches its colours but not its layout, and
# the sidebar rail, folder tiles and recents table in the design are layout.
#
# Browsing, opening, search, new folder, rename and trash all go through Gio,
# the same layer Nautilus uses. It never deletes -- Gio.File.trash() is the
# only removal path -- and it holds no route to root.
if [ -d "$REPO_ROOT/solvionyx-files" ] && [ "$EDITION" = "gnome" ]; then
  log "Installing Solvionyx Files"
  sudo install -d "$CHROOT_DIR/usr/share/solvionyx/files"
  copy_unix_file "$REPO_ROOT/solvionyx-files/solvionyx-files.py" \
    "$CHROOT_DIR/usr/share/solvionyx/files/solvionyx-files.py" 755
  copy_unix_file "$REPO_ROOT/solvionyx-files/solvionyx-files.css" \
    "$CHROOT_DIR/usr/share/solvionyx/files/solvionyx-files.css" 644
  copy_unix_file "$REPO_ROOT/solvionyx-files/solvionyx-files.desktop" \
    "$CHROOT_DIR/usr/share/applications/solvionyx-files.desktop" 644

  chroot_sh <<'EOF'
set -e
python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())"   /usr/share/solvionyx/files/solvionyx-files.py

# It must never be able to destroy data or reach for root. Quoted argv
# entries, not bare words -- grepping for the word alone flags the file's own
# comments, which is how a check ends up failing on correct code.
if grep -qE "[\"']sudo[\"']|[\"']pkexec[\"']" /usr/share/solvionyx/files/solvionyx-files.py; then
  echo "[BUILD] FATAL: Files invokes sudo/pkexec"; exit 1
fi
if grep -qE "\.delete\(" /usr/share/solvionyx/files/solvionyx-files.py; then
  echo "[BUILD] FATAL: Files calls Gio.File.delete() -- removal must be trash() only"; exit 1
fi
echo "[BUILD] Files: no privilege escalation, no permanent deletion"

# It claims to handle inode/directory, so make it the default handler rather
# than leaving two file managers fighting over folder clicks.
update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
EOF
  log "✓ Solvionyx Files installed"
fi

###############################################################################
# SOLVIONYX APP STORE
###############################################################################
# A real GTK 3 application, not a reskin of GNOME Software.
#
# GNOME Software is libadwaita, and libadwaita compiles its stylesheet into
# the binary and ignores GTK themes entirely (CLAUDE.md, platform
# constraints). The Aurora storefront cannot be reached by theming it, so it
# is its own app: AppStream for the catalogue, PackageKit for installs --
# which raises its own polkit prompt, so the store never runs as root.
if [ -d "$REPO_ROOT/solviony-store" ] && [ "$EDITION" = "gnome" ]; then
  log "Installing the Solvionyx App Store"
  sudo install -d "$CHROOT_DIR/usr/share/solvionyx/store"
  sudo install -d "$CHROOT_DIR/usr/lib/solvionyx/solviony-store"

  copy_unix_file "$REPO_ROOT/solviony-store/solvionyx-store.py" \
    "$CHROOT_DIR/usr/share/solvionyx/store/solvionyx-store.py" 755
  copy_unix_file "$REPO_ROOT/solviony-store/solvionyx-store.css" \
    "$CHROOT_DIR/usr/share/solvionyx/store/solvionyx-store.css" 644
  copy_unix_file "$REPO_ROOT/solviony-store/store_backend.py" \
    "$CHROOT_DIR/usr/lib/solvionyx/solviony-store/store_backend.py" 755
  copy_unix_file "$REPO_ROOT/solviony-store/solvionyx-store.desktop" \
    "$CHROOT_DIR/usr/share/applications/solvionyx-store.desktop" 644

  # The launcher's Icon= must resolve or the app grid shows a blank tile.
  if [ -f "$BRANDING_SRC/logo/solvionyx-logo.png" ]; then
    for _sz in 48 64 128 256; do
      sudo install -d "$CHROOT_DIR/usr/share/icons/hicolor/${_sz}x${_sz}/apps"
      sudo install -m 0644 "$BRANDING_SRC/logo/solvionyx-logo.png" \
        "$CHROOT_DIR/usr/share/icons/hicolor/${_sz}x${_sz}/apps/solvionyx-store.png"
    done
  fi

  chroot_sh <<'EOF'
set -e
python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())"   /usr/share/solvionyx/store/solvionyx-store.py
python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())"   /usr/lib/solvionyx/solviony-store/store_backend.py
# The backend is what the UI is useless without, and it is the half that
# talks to apt and AppStream. Run it for real rather than trusting that it
# parses: a catalogue call that errors here would ship a store that opens
# to an error line.
out="$(python3 /usr/lib/solvionyx/solviony-store/store_backend.py category graphics)"
printf '%s' "$out" | python3 -c "
import json,sys
d = json.load(sys.stdin)
if d.get('error'): print('[BUILD] FATAL: store backend errored:', d['error']); raise SystemExit(1)
n = len(d.get('apps', []))
if n == 0: print('[BUILD] FATAL: store backend returned an empty category'); raise SystemExit(1)
print(f'[BUILD] store backend OK ({n} apps in Graphics)')
"
gtk-update-icon-cache -f /usr/share/icons/hicolor >/dev/null 2>&1 || true
EOF
  log "✓ Solvionyx App Store installed"
fi

###############################################################################
# SOLVIONY STORE (Milestone 4, Task 4: rebrand GNOME Software consistently)
###############################################################################
if [ "$EDITION" = "gnome" ]; then
  # THIS LAUNCHER IS NO LONGER INSTALLED.
  #
  # It is named "Solviony Store" and runs gnome-software. Solvionyx now ships
  # its OWN store (solvionyx-store.desktop -> /usr/share/solvionyx/store), and
  # having two near-identically named entries -- solviony-store.desktop and
  # solvionyx-store.desktop, one letter apart -- meant clicking the wrong one
  # opened a completely different application. That is exactly what happened:
  # a bug report about "the Solviony store" turned out to be GNOME Software.
  #
  # The file is kept in the tree, not deleted, because it is the right
  # fallback if the native store is ever removed from an edition.
  log "Solviony Store: native store is the launcher; not installing the gnome-software alias"
  if false; then
  log "Rebranding GNOME Software as Solviony Store"
  # Real gap found here: branding/store/solviony-store.desktop already
  # existed in the repo (Name=Solviony Store, Exec=gnome-software) but was
  # never installed anywhere -- the builder only ever hid the original
  # launcher, leaving no visible way to open GNOME Software's actual
  # install/search/update UI at all except Control Center's "Store" button,
  # which just opens the marketing website, not the app itself.
  if [ -f "$BRANDING_SRC/store/solviony-store.desktop" ]; then
    sudo install -d "$CHROOT_DIR/usr/share/applications"
    copy_unix_file "$BRANDING_SRC/store/solviony-store.desktop" \
      "$CHROOT_DIR/usr/share/applications/solviony-store.desktop" 644
    log "✓ Solviony Store launcher installed"
  else
    log "✗ WARNING: $BRANDING_SRC/store/solviony-store.desktop not found"
  fi
  fi   # end: gnome-software alias deliberately disabled
  chroot_sh <<'EOF'
set -e
if [ -f /usr/share/applications/org.gnome.Software.desktop ]; then
  if grep -q '^NoDisplay=' /usr/share/applications/org.gnome.Software.desktop; then
    sed -i 's/^NoDisplay=.*/NoDisplay=true/' /usr/share/applications/org.gnome.Software.desktop || true
  else
    printf '\nNoDisplay=true\n' >> /usr/share/applications/org.gnome.Software.desktop
  fi
fi
update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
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
# SOLVIONY ID -- OAuth device-flow client (Milestone 2, Task 1)
###############################################################################
log "Installing Solviony ID"
SOLVIONY_ID_SRC="$REPO_ROOT/solviony_id"
sudo install -d "$CHROOT_DIR/usr/lib/solvionyx/solviony_id"
for f in "$SOLVIONY_ID_SRC"/*.py; do
  [ -f "$f" ] && copy_unix_file "$f" \
    "$CHROOT_DIR/usr/lib/solvionyx/solviony_id/$(basename "$f")" 644
done

copy_unix_file "$REPO_ROOT/solviony-id" "$CHROOT_DIR/usr/bin/solviony-id" 755

sudo install -d "$CHROOT_DIR/usr/lib/systemd/user"
for f in "$REPO_ROOT"/systemd/*.service; do
  [ -f "$f" ] && copy_unix_file "$f" \
    "$CHROOT_DIR/usr/lib/systemd/user/$(basename "$f")" 644
done

# User units, not system units -- this agent only ever needs to run as
# whichever user is logged in, so it inherently never runs as root.
# --global enables it for every user session without needing a specific
# uid to exist yet or `loginctl enable-linger`, which is what the plain
# `systemctl enable` used for /etc/systemd/system/ units elsewhere in this
# script can't do for a per-user unit -- there's no prior user-unit
# pattern in this repo to follow (checked), so this is standard systemd
# practice for "enabled by default for every user", not an invented one.
sudo chroot "$CHROOT_DIR" systemctl --global enable solviony-id-agent.service 2>&1 || true

# First-run sign-in step, invoked by solvionyx-firstboot.sh between
# gnome-initial-setup and the Welcome screen. It is the same SignInDialog and
# the same Session everything else uses -- only its position in the sequence
# is new -- and it exits immediately when the user is already signed in, so
# nobody is asked twice.
sudo install -d "$CHROOT_DIR/usr/libexec"
copy_unix_file "$REPO_ROOT/installer-scripts/solvionyx-firstrun-signin" \
  "$CHROOT_DIR/usr/libexec/solvionyx-firstrun-signin" 755
[ -f "$CHROOT_DIR/usr/lib/solvionyx/solviony_id/firstrun.py" ] || \
  fail "solviony_id/firstrun.py did not reach the chroot"

# A launcher in the app grid.
#
# Solviony Cloud CANNOT be added to Settings > Online Accounts: GNOME Online
# Accounts compiles its providers into libgoa-backend-1.0.so -- nine of them,
# counted in the shipped library -- and offers no plugin or config directory
# for a distribution to register a tenth. Adding one means patching and
# rebuilding gnome-online-accounts for every Debian point release.
#
# So sign-in gets its own launcher instead of living only inside Welcome,
# where somebody who skipped first boot would never find it again.
copy_unix_file "$REPO_ROOT/solviony_id/solviony-id.desktop" \
  "$CHROOT_DIR/usr/share/applications/solviony-id.desktop" 644

# The launcher's own icon. Installed into hicolor at every size the source
# provides, so the app grid, the dash and a notification each pick the size
# they want instead of scaling one bitmap badly.
if [ -d "$BRANDING_SRC/solviony-id/icons" ]; then
  _sid_icons=0
  for _d in "$BRANDING_SRC/solviony-id/icons"/*x*; do
    [ -d "$_d" ] || continue
    _sz="$(basename "$_d")"
    [ -f "$_d/solviony-id.png" ] || continue
    sudo install -d "$CHROOT_DIR/usr/share/icons/hicolor/$_sz/apps"
    sudo install -m 0644 "$_d/solviony-id.png" \
      "$CHROOT_DIR/usr/share/icons/hicolor/$_sz/apps/solviony-id.png"
    _sid_icons=$((_sid_icons + 1))
  done
  [ "$_sid_icons" -gt 0 ] || fail "branding/solviony-id/icons has no <size>x<size>/solviony-id.png"
  log "✓ Solviony ID icon installed ($_sid_icons sizes)"
fi
log "✓ Solviony ID installed"

###############################################################################
# UPDATE MANAGER -- PackageKit-based update checking (Milestone 5)
###############################################################################
log "Installing Solvionyx update manager"
UPDATE_MANAGER_SRC="$REPO_ROOT/update-manager"
sudo install -d "$CHROOT_DIR/usr/lib/solvionyx/update-manager"
for f in "$UPDATE_MANAGER_SRC"/*.py; do
  [ -f "$f" ] && copy_unix_file "$f" \
    "$CHROOT_DIR/usr/lib/solvionyx/update-manager/$(basename "$f")" 644
done
sudo chmod 755 "$CHROOT_DIR/usr/lib/solvionyx/update-manager/solvionyx-update-agent.py" 2>/dev/null || true
copy_unix_file "$REPO_ROOT/solvionyx-updates" "$CHROOT_DIR/usr/bin/solvionyx-updates" 755

sudo install -d "$CHROOT_DIR/usr/share/glib-2.0/schemas"
sudo cp "$UPDATE_MANAGER_SRC"/*.gschema.xml "$CHROOT_DIR/usr/share/glib-2.0/schemas/" 2>/dev/null || true
chroot_sh <<'EOF'
glib-compile-schemas /usr/share/glib-2.0/schemas >/dev/null 2>&1 || true
EOF

sudo install -d "$CHROOT_DIR/usr/lib/systemd/user"
for f in "$UPDATE_MANAGER_SRC"/*.service "$UPDATE_MANAGER_SRC"/*.timer; do
  [ -f "$f" ] && copy_unix_file "$f" \
    "$CHROOT_DIR/usr/lib/systemd/user/$(basename "$f")" 644
done

# Timer, not the bare service -- Type=oneshot service only ever runs when
# the timer fires it. User unit, same reasoning as solviony-id-agent above:
# PackageKit does its own polkit-based privilege escalation, this never
# needs root.
sudo chroot "$CHROOT_DIR" systemctl --global enable solvionyx-update-agent.timer 2>&1 || true
log "✓ Update manager installed"

###############################################################################
# SOLVIONY STORE -- paid-app purchase helper (Milestone 4, Task 3)
###############################################################################
# GNOME Software has no plugin hook this build script can realistically
# extend (a real GsPlugin is a compiled C shared object built against
# gnome-software's own versioned ABI) -- see solviony-store/purchase.py's
# own docstring. Standalone helper instead, triggered by a registered
# solviony-store:// URI scheme from the Solviony Store website, not from
# inside GNOME Software's own UI.
log "Installing Solviony Store purchase helper"
STORE_SRC="$REPO_ROOT/solviony-store"
sudo install -d "$CHROOT_DIR/usr/lib/solvionyx/solviony-store"
for f in "$STORE_SRC"/*.py; do
  [ -f "$f" ] && copy_unix_file "$f" \
    "$CHROOT_DIR/usr/lib/solvionyx/solviony-store/$(basename "$f")" 644
done

copy_unix_file "$REPO_ROOT/solviony-store-purchase" "$CHROOT_DIR/usr/bin/solviony-store-purchase" 755

sudo install -d "$CHROOT_DIR/usr/share/applications"
copy_unix_file "$STORE_SRC/solviony-store-purchase.desktop" \
  "$CHROOT_DIR/usr/share/applications/solviony-store-purchase.desktop" 644

# System-wide URI scheme association: `xdg-mime default` writes to the
# CURRENT user's ~/.config/mimeapps.list, which doesn't exist or mean
# anything meaningful inside the build chroot -- the actual system-wide
# mechanism (same one used for e.g. the default https:// handler) is
# /usr/share/applications/mimeapps.list's [Default Applications] section,
# which xdg-open's resolution order checks even with no per-user override.
sudo install -d "$CHROOT_DIR/usr/share/applications"
if [ -f "$CHROOT_DIR/usr/share/applications/mimeapps.list" ]; then
  sudo sed -i '/^x-scheme-handler\/solviony-store=/d' \
    "$CHROOT_DIR/usr/share/applications/mimeapps.list" 2>/dev/null || true
  if grep -q '^\[Default Applications\]' "$CHROOT_DIR/usr/share/applications/mimeapps.list" 2>/dev/null; then
    sudo sed -i '/^\[Default Applications\]/a x-scheme-handler/solviony-store=solviony-store-purchase.desktop' \
      "$CHROOT_DIR/usr/share/applications/mimeapps.list"
  else
    printf '\n[Default Applications]\nx-scheme-handler/solviony-store=solviony-store-purchase.desktop\n' | \
      sudo tee -a "$CHROOT_DIR/usr/share/applications/mimeapps.list" >/dev/null
  fi
else
  printf '[Default Applications]\nx-scheme-handler/solviony-store=solviony-store-purchase.desktop\n' | \
    sudo tee "$CHROOT_DIR/usr/share/applications/mimeapps.list" >/dev/null
fi

chroot_sh <<'EOF'
update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
EOF
log "✓ Solviony Store purchase helper installed"

###############################################################################
# Voice engines -- Milestone 3, Task 3 (local wake-word + STT, built 2026-09-07)
###############################################################################
# The old recognize_google()-based engines streamed live mic audio to
# Google by default -- the brief calls this "not negotiable". Replaced with
# openWakeWord (wake-word) + vosk (STT after wake), both fully local. See
# CLAUDE.md's Milestone 3 section for the full verification story
# (including a real ~360MB-vs-~200MB sizing correction the user was asked
# about before this was built).
sudo install -d "$CHROOT_DIR/opt/solvionyx-ai/voice"
for f in "$REPO_ROOT"/solviony-ai/solvy/voice/*.py; do
  [ -f "$f" ] && copy_unix_file "$f" \
    "$CHROOT_DIR/opt/solvionyx-ai/voice/$(basename "$f")" 644
done

# openwakeword, onnxruntime, and vosk are not packaged in Debian bookworm at
# all (checked directly against the real Packages index, not assumed) --
# pip is the only option. Installed into a dedicated venv, not the system
# Python, since this is the first non-apt-packaged Python dependency in
# this whole repo and shouldn't set a precedent of polluting system
# site-packages. --system-site-packages so it can still see the
# apt-installed python3-pyaudio and python3-gi (for the mic-is-live
# notification) without a second copy of either.
log "Creating voice-agent venv (openWakeWord + vosk)"
sudo chroot "$CHROOT_DIR" /bin/bash -c "
  python3 -m venv --system-site-packages /opt/solvionyx-ai/voice-venv &&
  /opt/solvionyx-ai/voice-venv/bin/pip install --quiet --no-deps \
    'openwakeword==0.4.0' onnxruntime numpy tqdm &&
  /opt/solvionyx-ai/voice-venv/bin/pip install --quiet vosk &&
  /opt/solvionyx-ai/voice-venv/bin/pip install --quiet pyttsx3
" 2>&1 || fail "voice-agent venv setup failed"

# Real, verified finding: openwakeword's own __init__.py unconditionally
# imports a training-only helper (train_custom_verifier) that pulls in
# scipy + scikit-learn -- 158MB combined -- even though this codebase only
# ever uses openwakeword.model.Model for inference, never training. Patch
# out that one dead import rather than installing 158MB of genuinely
# unused weight; asked the user first (they chose this over shipping the
# full unmodified dependency chain). Confirmed working with the import
# removed: Model still loads and predicts correctly with neither scipy nor
# scikit-learn installed.
OWW_INIT="$CHROOT_DIR/opt/solvionyx-ai/voice-venv/lib/python3."*"/site-packages/openwakeword/__init__.py"
for f in $OWW_INIT; do
  [ -f "$f" ] || continue
  sudo sed -i '/from openwakeword.custom_verifier_model import train_custom_verifier/d' "$f"
  sudo sed -i "s/__all__ = \['Model', 'VAD', 'train_custom_verifier'\]/__all__ = ['Model', 'VAD']/" "$f"
done

# vosk-model-small-en-us-0.15 (~68MB unzipped) -- not pip-installable, vosk
# only ships the Python bindings + native library. Downloaded at build
# time from the model's official host, same trust boundary as every other
# apt/pip source this build already depends on over the network.
log "Downloading vosk STT model"
VOSK_MODEL_DIR="$CHROOT_DIR/usr/share/solvionyx/voice-models"
sudo install -d "$VOSK_MODEL_DIR"
VOSK_MODEL_ZIP="/tmp/vosk-model-small-en-us-0.15.zip"
if [ ! -f "$VOSK_MODEL_DIR/vosk-model-small-en-us-0.15/README" ]; then
  curl -sL -o "$VOSK_MODEL_ZIP" \
    "https://alphacephei.com/vosk/models/vosk-model-small-en-us-0.15.zip" \
    || fail "vosk model download failed"
  sudo unzip -q -o "$VOSK_MODEL_ZIP" -d "$VOSK_MODEL_DIR" || fail "vosk model unzip failed"
  rm -f "$VOSK_MODEL_ZIP"
fi
log "✓ Voice-agent venv + vosk model installed"

# systemd --user unit, same reasoning as solviony-id-agent and the update
# agent: needs a real logged-in session's PulseAudio/PipeWire + mic access,
# never a system service.
sudo install -d "$CHROOT_DIR/usr/lib/systemd/user"
copy_unix_file "$REPO_ROOT/solviony-ai/solvy/voice/solvy-voice-agent.service" \
  "$CHROOT_DIR/usr/lib/systemd/user/solvy-voice-agent.service" 644
sudo chroot "$CHROOT_DIR" systemctl --global enable solvy-voice-agent.service 2>&1 || true
log "✓ Solvy voice agent service enabled"

###############################################################################
# LOCALE
###############################################################################
# The image shipped with NO generated locale at all: /etc/locale.gen had every
# entry commented out, /usr/lib/locale held only C.utf8, and
# /etc/default/locale carried nothing but the "generated by update-locale"
# header.
#
# That is why GNOME Terminal opened and closed instantly. VTE needs a UTF-8
# locale; without one gnome-terminal-server fails to start and the window
# disappears the moment it appears, with no error anywhere the user can see.
# It also leaves every program falling back to the C locale, so sorting,
# date formatting and character handling are all wrong.
#
# The `locales` package was installed all along -- it is in the mmdebstrap
# --include list -- but nothing ever ran locale-gen.
log "Generating the default locale"
chroot_sh <<'EOF'
set -e
SOLVIONYX_LOCALE="en_US.UTF-8"

sed -i "s/^# *\(en_US.UTF-8 UTF-8\)/\1/" /etc/locale.gen
grep -q "^en_US.UTF-8 UTF-8" /etc/locale.gen || echo "en_US.UTF-8 UTF-8" >> /etc/locale.gen
# C.UTF-8 as well: it is what systemd units and scripts fall back to, and it
# costs nothing to have present.
grep -q "^C.UTF-8 UTF-8" /etc/locale.gen 2>/dev/null || echo "C.UTF-8 UTF-8" >> /etc/locale.gen

locale-gen
update-locale LANG="$SOLVIONYX_LOCALE" LANGUAGE="en_US:en"

# Prove it rather than trusting the exit code -- this is the check that would
# have caught the missing locale in the first place.
if ! locale -a 2>/dev/null | grep -qi "^en_US.utf8$"; then
  echo "[BUILD] FATAL: en_US.UTF-8 was not generated"
  locale -a 2>&1 | sed 's/^/[BUILD]        /'
  exit 1
fi
grep -q "^LANG=" /etc/default/locale || {
  echo "[BUILD] FATAL: /etc/default/locale has no LANG"
  exit 1
}
echo "[BUILD] locale ready: $(grep '^LANG=' /etc/default/locale)"
EOF

log "✓ Locale generated"

###############################################################################
# WINDOWS APPLICATION SUPPORT (Wine)
###############################################################################
# Lets Solvionyx OS run Windows .exe and .msi software.
#
# i386 is enabled here rather than only under GAMING=1: a very large share of
# Windows software is still 32-bit, and wine64 alone silently refuses those
# with "unsupported 32-bit binary" -- which reads as "Wine is broken" to
# somebody who just wanted their app to open. wine32:i386 is what makes them
# work, and it is what `wine` the metapackage recommends.
#
# wine-binfmt registers the PE format with the kernel's binfmt_misc, so an
# .exe is executable directly rather than needing `wine foo.exe` typed at it.
# That is what makes double-clicking one in Files behave the way a user
# expects.
log "Enabling Windows application support (Wine)"

if ! sudo chroot "$CHROOT_DIR" dpkg --print-foreign-architectures | grep -q i386; then
  sudo chroot "$CHROOT_DIR" dpkg --add-architecture i386
  sudo chroot "$CHROOT_DIR" /bin/bash -c "DEBIAN_FRONTEND=noninteractive apt-get update" \
    || fail "apt-get update failed after enabling i386 for Wine"
fi

# contrib is already enabled in sources.list (winetricks lives there).
sudo chroot "$CHROOT_DIR" /bin/bash -c "DEBIAN_FRONTEND=noninteractive apt-get install -y \
  wine wine64 wine32 wine-binfmt winetricks \
  2>&1" || fail "Wine install failed"

# A Windows binary is still a binary. Registering it with binfmt_misc means a
# double-click runs it, so the launcher below asks first rather than silently
# executing something out of a download folder.
sudo install -d "$CHROOT_DIR/usr/local/bin"
copy_unix_file "$REPO_ROOT/installer-scripts/solvionyx-run-windows-app" \
  "$CHROOT_DIR/usr/local/bin/solvionyx-run-windows-app" 755

sudo install -d "$CHROOT_DIR/usr/share/applications"
copy_unix_file "$REPO_ROOT/branding/windows-apps/solvionyx-windows-app.desktop" \
  "$CHROOT_DIR/usr/share/applications/solvionyx-windows-app.desktop" 644

chroot_sh <<'EOF'
set -e
# Make the handler the default for Windows executables and installers, so
# opening one from Files or the browser goes through it.
for mime in application/x-ms-dos-executable application/x-msi \
            application/x-ms-shortcut application/vnd.microsoft.portable-executable; do
  xdg-mime default solvionyx-windows-app.desktop "$mime" 2>/dev/null || true
done
update-desktop-database /usr/share/applications >/dev/null 2>&1 || true

# Confirm the pieces are actually there rather than trusting apt's exit code.
command -v wine >/dev/null || { echo "[BUILD] FATAL: wine is not on PATH"; exit 1; }
[ -x /usr/local/bin/solvionyx-run-windows-app ]   || { echo "[BUILD] FATAL: Windows app launcher missing"; exit 1; }
echo "[BUILD] Wine $(wine --version 2>/dev/null || echo '?') ready"
EOF

log "✓ Windows application support installed"


# ===== PHASE 3 START — AI ASSISTANT & BACKGROUND SERVICE =====
log "Installing Solvionyx AI Assistant (Solvy)"

# Install Python dependencies (including notifications and app indicator)
sudo chroot "$CHROOT_DIR" /bin/bash -c "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends python3 python3-gi gir1.2-gtk-3.0 gir1.2-notify-0.7 gir1.2-ayatanaappindicator3-0.1 gir1.2-packagekitglib-1.0 libnotify-bin 2>&1 || true"

# Create AI service directory
sudo install -d "$CHROOT_DIR/opt/solvionyx-ai"
sudo install -d "$CHROOT_DIR/etc/solvionyx"

# copy_unix_file() is now defined near the top of this script (line ~24),
# not here -- see that definition's comment for why.

# Core AI service files
# Shared client helper. Every Solvy front end imports it from
# /opt/solvionyx-ai, so a missing copy breaks the CLI, the tray, the quick
# dialog, the launcher and the voice agent at once -- fail rather than ship
# that.
if [ -f "$REPO_ROOT/solviony-ai/solvy_endpoint.py" ]; then
  copy_unix_file "$REPO_ROOT/solviony-ai/solvy_endpoint.py" \
    "$CHROOT_DIR/opt/solvionyx-ai/solvy_endpoint.py" 644
else
  fail "Missing solviony-ai/solvy_endpoint.py"
fi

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

# No dedicated system user any more. The AI service was a system unit running
# as `solvionyx-ai` on 127.0.0.1:8765; it is now a PER-USER unit, because:
#
#   * Solvy authenticates as the signed-in person, and the Solviony ID token
#     lives in that user's keyring -- unreadable by a separate system account,
#     so the cloud provider is impossible in the old shape; and
#   * that TCP port had no authentication, so any local user could query it.
#     Tolerable while it held one machine-wide key; with a per-user token it
#     would mean one user spending another's quota and reading their history.
#
# Each session now gets its own instance and its own socket under
# $XDG_RUNTIME_DIR. Remove a stale account left by an older build.
sudo chroot "$CHROOT_DIR" /bin/bash -c "
  id -u solvionyx-ai >/dev/null 2>&1 && userdel solvionyx-ai 2>/dev/null || true
" || true
sudo rm -f "$CHROOT_DIR/etc/systemd/system/solvionyx-ai.service"
sudo rm -f "$CHROOT_DIR/etc/systemd/system/multi-user.target.wants/solvionyx-ai.service"

# Install the per-user systemd unit.
if [ -f "$REPO_ROOT/solviony-ai/solvionyx-ai.service" ]; then
  sudo install -d "$CHROOT_DIR/usr/lib/systemd/user"
  copy_unix_file "$REPO_ROOT/solviony-ai/solvionyx-ai.service" \
    "$CHROOT_DIR/usr/lib/systemd/user/solvionyx-ai.service" 644
  log "✓ Solvy AI user unit installed"
else
  fail "Missing solviony-ai/solvionyx-ai.service"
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

# First-run AI provider key setup -- Milestone 3, Task 1. Previously
# never installed at all (zero references anywhere in this script), and
# its own trigger flag was never created either (fixed in apply-setup
# above) -- doubly inert. Repurposed onto the unified /etc/solvionyx/ai.env
# path ai_service.py already reads, via a pkexec-invoked helper rather
# than writing the system-wide file directly (this dialog runs as the
# regular logged-in user, which was never able to write to /etc/solvionyx/
# or remove files under /etc/xdg/autostart/ -- the same privilege gap
# apply-setup already solves for OOBE proper, mirrored here).
ONBOARDING_SRC="$REPO_ROOT/solviony-ai/solvy/onboarding"
if [ -f "$ONBOARDING_SRC/solvy-onboarding.py" ]; then
  sudo install -d "$CHROOT_DIR/usr/libexec/solvionyx-ai"
  copy_unix_file "$REPO_ROOT/solviony-ai/solvy-ai-set-keys" \
    "$CHROOT_DIR/usr/libexec/solvionyx-ai/set-keys" 755

  copy_unix_file "$ONBOARDING_SRC/solvy-onboarding.py" \
    "$CHROOT_DIR/usr/libexec/solvionyx-ai/solvy-onboarding.py" 755
  copy_unix_file "$ONBOARDING_SRC/solvy-onboarding.desktop" \
    "$CHROOT_DIR/etc/xdg/autostart/solvy-onboarding.desktop" 644

  sudo install -d "$CHROOT_DIR/etc/polkit-1/rules.d"
  sudo tee "$CHROOT_DIR/etc/polkit-1/rules.d/49-solvionyx-ai.rules" >/dev/null <<'EOF'
polkit.addRule(function(action, subject) {
  if (action.id == "org.freedesktop.policykit.exec" &&
      subject.isActive && subject.local) {
    var cmd = action.lookup("command_line");
    if (cmd && cmd.indexOf("/usr/libexec/solvionyx-ai/set-keys") !== -1) {
      return polkit.Result.YES;
    }
  }
});
EOF
  log "✓ Solvy AI onboarding installed"
else
  log "✗ WARNING: solvy-onboarding.py not found at $ONBOARDING_SRC"
fi

# Enable for every user. `systemctl --global enable` writes into
# /etc/systemd/user/..., which applies to each user's manager at login --
# the user-unit equivalent of the old system-wide enable, and the same
# mechanism solvy-voice-agent already uses.
log "Enabling Solvy AI service for all users..."
sudo chroot "$CHROOT_DIR" /bin/bash -c "systemctl --global enable solvionyx-ai.service 2>&1 || true"

log "Solvionyx AI Assistant (Solvy) installation complete"
log "Phase 2 features: CLI tool, quick dialog, system tray, notifications"
# ===== PHASE 3 END =====

###############################################################################
# WELCOME APP (first-boot welcome screen)
###############################################################################
log "Installing Solvionyx Welcome App"

sudo install -d "$CHROOT_DIR/usr/share/solvionyx/welcome-app"
sudo install -d "$CHROOT_DIR/usr/share/solvionyx/welcome-app/ui"
sudo install -d "$CHROOT_DIR/etc/xdg/autostart"

# The GTK 3 stylesheet the app loads at startup. Without it the window still
# opens -- the app treats a missing or unparseable sheet as "unstyled but
# usable" -- but it would be stock Adwaita grey instead of Aurora.
if [ -f "$WELCOME_SRC/solvionyx-welcome.css" ]; then
  copy_unix_file "$WELCOME_SRC/solvionyx-welcome.css" \
    "$CHROOT_DIR/usr/share/solvionyx/welcome-app/solvionyx-welcome.css" 644
else
  fail "Missing welcome stylesheet: $WELCOME_SRC/solvionyx-welcome.css"
fi

# Main welcome script
if [ -f "$WELCOME_SRC/solvionyx-welcome.py" ]; then
  copy_unix_file "$WELCOME_SRC/solvionyx-welcome.py" \
    "$CHROOT_DIR/usr/share/solvionyx/welcome-app/solvionyx-welcome.py" 755
  log "✓ Welcome app installed"
else
  log "✗ WARNING: solvionyx-welcome.py not found at $WELCOME_SRC"
fi

# First-boot helper script
if [ -f "$WELCOME_SRC/solvionyx-firstboot.sh" ]; then
  copy_unix_file "$WELCOME_SRC/solvionyx-firstboot.sh" \
    "$CHROOT_DIR/usr/share/solvionyx/welcome-app/solvionyx-firstboot.sh" 755
fi

# UI assets
if [ -d "$WELCOME_SRC/ui" ]; then
  sudo cp -r "$WELCOME_SRC/ui/." "$CHROOT_DIR/usr/share/solvionyx/welcome-app/ui/" 2>/dev/null || true
  log "✓ Welcome UI assets installed"
fi

# Desktop launcher — install into applications (for manual launch)
if [ -f "$WELCOME_SRC/solvionyx-welcome.desktop" ]; then
  copy_unix_file "$WELCOME_SRC/solvionyx-welcome.desktop" \
    "$CHROOT_DIR/usr/share/applications/solvionyx-welcome.desktop" 644
fi

# Autostart entry -- runs on first login after install.
#
# This used to exec solvionyx-welcome.py DIRECTLY, which bypassed
# solvionyx-firstboot.sh entirely. Three consequences, all real:
#   * gnome-initial-setup never ran from here, so the documented first-run
#     order (initial setup, then Welcome) did not happen;
#   * /var/lib/solvionyx/firstboot was never cleared, because firstboot.sh is
#     the only thing that clears it;
#   * and there was no gate at all on re-showing, so Welcome came back on
#     every single login with no way to turn it off.
#
# Going through firstboot.sh restores the intended sequence and gives the
# "Show this screen at startup" checkbox something to actually switch: it
# writes the standard freedesktop override at
# ~/.config/autostart/solvionyx-welcome.desktop with
# X-GNOME-Autostart-enabled=false, which shadows this entry.
sudo tee "$CHROOT_DIR/etc/xdg/autostart/solvionyx-welcome.desktop" >/dev/null <<'WEOF'
[Desktop Entry]
Type=Application
Name=Solvionyx Welcome
Exec=/usr/share/solvionyx/welcome-app/solvionyx-firstboot.sh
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

# Copy branding assets (best effort)
sudo cp -a "$BRANDING_SRC/plymouth/." \
  "$CHROOT_DIR/usr/share/plymouth/themes/solvionyx/" 2>/dev/null || true

# The copy above puts the artwork under solvionyx-aurora/, NOT at the theme
# root, so the script's Image("...") lookups resolved to nothing and the splash
# rendered as a black screen. Place the logo explicitly at the theme root and
# fail loudly if it is missing -- a silent black boot splash is worse than a
# build error.
sudo install -m 644 "$BRANDING_SRC/plymouth/solvionyx-logo.png" \
  "$CHROOT_DIR/usr/share/plymouth/themes/solvionyx/logo.png" \
  || fail "Plymouth logo missing: $BRANDING_SRC/plymouth/solvionyx-logo.png"

###############################################################################
# Ensure VALID Plymouth theme (failsafe)
###############################################################################
sudo tee "$CHROOT_DIR/usr/share/plymouth/themes/solvionyx/solvionyx.plymouth" >/dev/null <<'EOF'
[Plymouth Theme]
Name=Solvionyx
Description=Solvionyx OS Aurora Boot
ModuleName=script

[script]
ImageDir=/usr/share/plymouth/themes/solvionyx
ScriptFile=/usr/share/plymouth/themes/solvionyx/solvionyx.script
EOF

sudo tee "$CHROOT_DIR/usr/share/plymouth/themes/solvionyx/solvionyx.script" >/dev/null <<'EOF'
# =====================================================
# Solvionyx OS Plymouth Script
#
# Deliberately minimal. A script error in Plymouth means NO splash at all --
# a black screen, which is the exact bug this replaces. So this uses only
# long-standing, widely supported script API (Window background colours,
# Image, Sprite, SetOpacity, SetRefreshFunction) and depends on exactly one
# asset, logo.png, which the builder installs and verifies.
#
# The previous version loaded background.png (never present at the theme root)
# and called Spinner()/KernelCommandLine(), neither of which is standard.
# =====================================================

screen_width  = Window.GetWidth();
screen_height = Window.GetHeight();

# Solid black field.
Window.SetBackgroundTopColor(0.0, 0.0, 0.0);
Window.SetBackgroundBottomColor(0.0, 0.0, 0.0);

# Centred logo.
logo   = Image("logo.png");
sprite = Sprite(logo);
sprite.SetPosition(
  (screen_width  - logo.GetWidth())  / 2,
  (screen_height - logo.GetHeight()) / 2
);
sprite.SetOpacity(1.0);

# Slow breathing pulse so the screen is visibly alive during a long boot.
progress = 0;
fun refresh_callback() {
  progress++;
  # 0.65 .. 1.0 sine-free triangle wave, ~2.4s period at 50Hz refresh.
  phase = progress % 120;
  if (phase > 60) {
    phase = 120 - phase;
  }
  sprite.SetOpacity(0.65 + (phase / 60) * 0.35);
}
Plymouth.SetRefreshFunction(refresh_callback);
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

# Ensure plymouth hooks are embedded.
# -k all matters: without it update-initramfs only rebuilds the NEWEST kernel,
# so the Solvionyx theme landed in 6.1.0-52's initrd while the ISO shipped
# 6.1.0-50's -- which still had Debian's theme, hence the "debian 12" splash.
update-initramfs -u -k all

EOF

###############################################################################
# REMOVE DEBIAN BRANDING (watermark, fallback assets)
###############################################################################
log "Removing Debian branding and enforcing Solvionyx identity"
sudo rm -f "$CHROOT_DIR/usr/share/plymouth/themes/text/debian-logo.png" || true
sudo rm -f "$CHROOT_DIR/usr/share/pixmaps/debian-logo.png" || true
sudo rm -f "$CHROOT_DIR/usr/share/pixmaps/debian.png" || true
sudo rm -f "$CHROOT_DIR/usr/share/gnome-control-center/pixmaps/debian-logo.png" || true

# The Debian swirl still shipped in the GNOME icon theme, so anything asking the
# icon theme for a distributor mark rendered Debian's.
sudo find "$CHROOT_DIR/usr/share/icons" -iname '*debian*' -delete 2>/dev/null || true

# ...and it also survived in pixmaps and desktop-base, which is where the red
# swirl used as the login-screen user avatar came from. Replace rather than
# delete: other packages reference these paths, and a missing file renders as a
# broken image while a replaced one just shows the Solvionyx mark.
if [ -f "$CHROOT_DIR/usr/share/pixmaps/solvionyx.png" ]; then
  for _d in "$CHROOT_DIR"/usr/share/pixmaps/debian*.png \
            "$CHROOT_DIR"/usr/share/desktop-base/debian-logos/*.png \
            "$CHROOT_DIR"/usr/share/desktop-base/debian-logos/*.svg; do
    [ -f "$_d" ] && sudo cp -f "$CHROOT_DIR/usr/share/pixmaps/solvionyx.png" "$_d" 2>/dev/null || true
  done
fi
# Default user avatar. Without one the greeter falls back to whatever the
# stack offers, which on a Debian base is the red swirl -- it showed up in the
# login panel even with every debian*.png already replaced.
#
# Use the SQUARE mark, not solvionyx.png: that one is the 714x140 wordmark and
# an avatar slot is a circle, so it would be squashed. solvionyx-cleanup-installer
# then points the created account's AccountsService Icon at this file, so the
# fallback never gets a say.
sudo install -d "$CHROOT_DIR/usr/share/pixmaps/faces"
if [ -f "$CHROOT_DIR/usr/share/pixmaps/solvionyx-mark.png" ]; then
  sudo cp -f "$CHROOT_DIR/usr/share/pixmaps/solvionyx-mark.png" \
    "$CHROOT_DIR/usr/share/pixmaps/faces/solvionyx.png"
else
  fail "No square mark for the default avatar"
fi

# Debian's own Plymouth theme -- unused once solvionyx is the default, but it is
# still selectable and still carries Debian artwork.
sudo rm -rf "$CHROOT_DIR/usr/share/plymouth/themes/debian-theme" || true

# /etc/motd still greeted every TTY login with "Debian GNU/Linux ...".
sudo tee "$CHROOT_DIR/etc/motd" >/dev/null <<'MOTDEOF'

Solvionyx OS Aurora

The programs included with Solvionyx OS are free software; the exact
distribution terms for each program are described in the individual files in
/usr/share/doc/*/copyright.

Solvionyx OS comes with ABSOLUTELY NO WARRANTY, to the extent permitted by
applicable law.

MOTDEOF

# NOTE: os-release keeps ID_LIKE=debian deliberately. That field is a
# machine-readable compatibility hint (Flatpak, package tooling and countless
# scripts branch on it); it is not user-visible branding, and clearing it breaks
# software that legitimately needs to know this is a Debian derivative.

###############################################################################
# FORCE SYSTEM LOGO (LSB + GNOME + Plymouth fallback)
###############################################################################
chroot_sh <<'EOF'
set -e
mkdir -p /usr/share/pixmaps
cp /usr/share/pixmaps/solvionyx.png /usr/share/pixmaps/distributor-logo.png || true
cp /usr/share/pixmaps/solvionyx.png /usr/share/pixmaps/debian-logo.png || true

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
Exec=/usr/bin/solvionyx-login-sound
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
# Installer helper scripts. The Calamares shellprocess `script:` schema takes a
# single shell string per entry and has NO `args:` key -- the previous configs
# used command:/args: and had their args silently dropped, so Calamares ran a
# bare /bin/bash and none of these steps did anything. The real logic lives in
# these files now, and the configs just invoke them.
log "Installing Calamares shellprocess helper scripts"
sudo install -d "$CHROOT_DIR/usr/local/bin"
for _s in solvionyx-installer-common.sh solvionyx-mount-target solvionyx-unpack \
          solvionyx-verify-target solvionyx-install-bootloader solvionyx-cleanup-installer \
          solvionyx-greeter-rollback; do
  if [ -f "$REPO_ROOT/installer-scripts/$_s" ]; then
    copy_unix_file "$REPO_ROOT/installer-scripts/$_s" \
      "$CHROOT_DIR/usr/local/bin/$_s" 755
    log "  installed $_s"
  else
    fail "Missing installer script: installer-scripts/$_s"
  fi
done

sudo install -d "$CHROOT_DIR/etc/calamares/modules"

# Copy module configurations from branding/calamares/modules first
if [ -d "$CHROOT_DIR/usr/share/calamares/modules" ]; then
  sudo cp -a "$CHROOT_DIR/usr/share/calamares/modules/." "$CHROOT_DIR/etc/calamares/modules/" || true
  log "  Copied module configs from branding"
fi

# Copy additional module configurations from repository root
log "Copying additional Calamares module configurations from repository root"
for conf in partition.conf bootloader.conf keyboard.conf locale.conf \
            unpackfs.conf welcome.conf finished.conf displaymanager.conf; do
  if [ -f "$REPO_ROOT/$conf" ]; then
    sudo cp "$REPO_ROOT/$conf" "$CHROOT_DIR/etc/calamares/modules/$conf"
    log "  Copied $conf"
  fi
done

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
if [ ! -f "$CHROOT_DIR/usr/share/calamares/branding/solvionyx/logo.png" ]; then
  sudo install -m 0644 "$SOLVIONYX_LOGO" "$CHROOT_DIR/usr/share/calamares/branding/solvionyx/logo.png" || true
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
  bootloaderEntryName: "Solvionyx OS"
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
# Milestone 3: nothing previously created this, which meant
# solvy-onboarding.py's own trigger condition could never be true and the
# AI-provider setup dialog was permanently inert regardless of whether it
# was installed or autostarted. Touched here so it appears exactly once,
# on the first real login right after account creation.
touch /var/lib/solvionyx/first-boot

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

# OOBE wizard -- tracked at oobe/solvionyx-oobe.py (extracted from what
# used to be an inline heredoc here, specifically so it's testable and
# reviewable as a diff; see CLAUDE.md's Milestone 2 notes). Includes the
# Solviony ID sign-in page (Milestone 2, Task 2).
copy_unix_file "$REPO_ROOT/oobe/solvionyx-oobe.py" "$CHROOT_DIR/usr/bin/solvionyx-oobe" 755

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

# Installer mode must show the INSTALLER, nothing else.
#
# The target above only pulls in graphical.target, so installer mode used to
# start a full GNOME session: the Welcome app, GNOME's "Connect Your Online
# Accounts" and Calamares all autostarted together and the session landed on
# the Activities overview instead of the installer. Strip every non-installer
# autostart before the display manager starts.
#
# This runs unconditionally and decides for itself from /proc/cmdline, so
# ordering is plain multi-user.target -> gdm and the installed system (which
# never carries that cmdline) keeps its Welcome-app autostart intact.
cat > /usr/local/bin/solvionyx-installer-prep <<'EOL'
#!/bin/bash
# Suppress non-installer autostarts when booted in installer-only mode.
grep -q "systemd.unit=solvionyx-installer.target" /proc/cmdline 2>/dev/null || exit 0

for f in \
  /etc/xdg/autostart/solvionyx-welcome.desktop \
  /etc/xdg/autostart/solvy-onboarding.desktop \
  /etc/xdg/autostart/solvy-tray.desktop \
  /etc/xdg/autostart/solvionyx-login-sound.desktop \
  /etc/xdg/autostart/gnome-initial-setup-first-login.desktop \
  /etc/xdg/autostart/gnome-welcome-tour.desktop
do
  [ -e "$f" ] && rm -f "$f"
done

# Anything else GNOME ships that opens a first-run wizard.
rm -f /etc/xdg/autostart/gnome-initial-setup*.desktop 2>/dev/null || true
rm -f /usr/share/applications/gnome-initial-setup.desktop 2>/dev/null || true

exit 0
EOL
chmod +x /usr/local/bin/solvionyx-installer-prep

cat > /etc/systemd/system/solvionyx-installer-prep.service <<'EOL'
[Unit]
Description=Prepare installer-only session (suppress non-installer autostarts)
Before=gdm.service display-manager.service
After=local-fs.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/bin/solvionyx-installer-prep

[Install]
WantedBy=multi-user.target
EOL

systemctl enable solvionyx-installer-prep.service 2>/dev/null || true

# live-config component -- the only place with the right ordering guarantees:
# it runs after live-config has created the live user and before the display
# manager starts.
#
# GNOME's initial-setup wizard kept appearing in installer mode even after its
# xdg autostart file was deleted, because the real trigger is a systemd USER
# unit: /usr/lib/systemd/user/gnome-session.target.wants/
# gnome-initial-setup-first-login.service. Both of its units are gated on
#   ConditionPathExists=!%E/gnome-initial-setup-done
# so dropping that marker in the live user's config dir is the supported way to
# suppress it -- and it is scoped to the LIVE user only. The account Calamares
# creates has no marker, so the wizard still runs on first boot of the installed
# system, which is where it belongs.
mkdir -p /lib/live/config
cat > /lib/live/config/9000-solvionyx-session <<'LCEOF'
#!/bin/sh
# Shape the Solvionyx live session.
[ -r /lib/live/config.sh ] && . /lib/live/config.sh

LIVE_USERNAME="${LIVE_USERNAME:-liveuser}"
for _p in $(cat /proc/cmdline 2>/dev/null); do
	case "${_p}" in
		live-config.username=*|username=*)
			LIVE_USERNAME="${_p#*username=}"
			;;
	esac
done

_HOME="$(getent passwd "${LIVE_USERNAME}" 2>/dev/null | cut -d: -f6)"
[ -n "${_HOME}" ] || _HOME="/home/${LIVE_USERNAME}"

# Suppress GNOME initial setup for the LIVE user only.
mkdir -p "${_HOME}/.config"
: > "${_HOME}/.config/gnome-initial-setup-done"
chown -R "${LIVE_USERNAME}":"${LIVE_USERNAME}" "${_HOME}/.config" 2>/dev/null || true

# Installer-only mode: Calamares and nothing else.
if grep -q "systemd.unit=solvionyx-installer.target" /proc/cmdline 2>/dev/null; then
	rm -f /etc/xdg/autostart/solvionyx-welcome.desktop \
	      /etc/xdg/autostart/solvy-onboarding.desktop \
	      /etc/xdg/autostart/solvy-tray.desktop \
	      /etc/xdg/autostart/solvionyx-login-sound.desktop \
	      /etc/xdg/autostart/gnome-initial-setup-copy-worker.desktop \
	      /etc/xdg/autostart/gnome-initial-setup-first-login.desktop
fi

exit 0
LCEOF
chmod +x /lib/live/config/9000-solvionyx-session

# Force X11 for the live session. Calamares now runs as root (see the autostart
# above) and a root process cannot connect to the logged-in user's Wayland
# socket, so an installer launched via pkexec would have no display at all.
# Debian ships this line commented out in /etc/gdm3/daemon.conf.
mkdir -p /etc/gdm3
if [ -f /etc/gdm3/daemon.conf ]; then
  sed -i 's/^#*WaylandEnable=.*/WaylandEnable=false/' /etc/gdm3/daemon.conf
  grep -q '^WaylandEnable=false' /etc/gdm3/daemon.conf || \
    sed -i '/^\[daemon\]/a WaylandEnable=false' /etc/gdm3/daemon.conf
fi

# CRITICAL: Configure GDM autologin at boot based on boot mode
cat > /usr/local/bin/solvionyx-gdm-config <<'EOL'
#!/bin/bash
# Configure GDM autologin for liveuser in both live and installer modes.
set -e

# DO NOTHING ON AN INSTALLED SYSTEM.
#
# This writes AutomaticLogin=liveuser. On an installed machine there is no
# liveuser, so GDM would try to auto-log-in an account that does not exist and
# the login screen becomes unusable. The service was left ENABLED on installed
# systems and only ever failed harmlessly by accident -- it ran before the root
# filesystem was writable and could not write the file. Relying on one bug to
# neutralise another is not a safety mechanism.
#
# The user is the condition, not the boot mode: liveuser exists only on the
# live image, which is exactly when this should run.
if ! id -u liveuser >/dev/null 2>&1; then
    echo "solvionyx-gdm-config: no liveuser on this system; leaving GDM alone."
    exit 0
fi

mkdir -p /etc/gdm3

cat > /etc/gdm3/custom.conf <<'GDMCONF'
[daemon]
AutomaticLoginEnable=true
AutomaticLogin=liveuser
InitialSetupEnable=false

[security]

[xdmcp]

[chooser]

[debug]
GDMCONF

# Restart GDM if it's already running
if systemctl is-active --quiet gdm3 || systemctl is-active --quiet gdm; then
  systemctl restart gdm3 2>/dev/null || systemctl restart gdm 2>/dev/null || true
fi
EOL

chmod +x /usr/local/bin/solvionyx-gdm-config

# Service to configure GDM before it starts
cat > /etc/systemd/system/solvionyx-gdm-config.service <<'EOL'
[Unit]
Description=Configure GDM for Solvionyx Live/Installer Mode
Before=gdm.service gdm3.service display-manager.service

# DefaultDependencies=no WAS THE BUG. Dropping the default dependencies also
# drops the implicit ordering after sysinit.target, so this ran while the root
# filesystem was still read-only and failed on every single boot with
#
#   /usr/local/bin/solvionyx-gdm-config: line 7:
#       /etc/gdm3/custom.conf: Read-only file system
#
# leaving systemd permanently "degraded". It still has to run before the
# display manager, which the Before= above already guarantees; it does not
# need to run before the filesystem is usable.
After=local-fs.target
RequiresMountsFor=/etc

# Nothing to do without liveuser, and the script exits 0 in that case anyway.
# Stating it here keeps an installed system from even starting the unit.
ConditionPathExists=/home/liveuser

[Service]
Type=oneshot
ExecStart=/usr/local/bin/solvionyx-gdm-config
RemainAfterExit=yes

[Install]
WantedBy=graphical.target
EOL

systemctl enable solvionyx-gdm-config.service || true

# XDG Autostart for Calamares (GNOME-native, installer-mode-only)
# Uses minimal conditional launcher to detect installer mode from kernel cmdline
mkdir -p /usr/local/bin
cat > /usr/local/bin/solvionyx-calamares-autostart <<'EOL'
#!/bin/bash
# Installer-mode detector. Launches Calamares ONLY in installer mode -- and as
# ROOT.
#
# This used to `exec calamares`, i.e. as liveuser. Calamares is designed to run
# as root; unprivileged it cannot mount anything, and its mount module treats a
# failed mount as a warning rather than an error, so the install silently
# proceeded against an empty target. The visible symptom was:
#     mount: /tmp/calamares-root-XXXXXXXX: must be superuser to use mount.
#
# pkexec is Debian's own launch path: calamares ships a polkit action with
# exec.path=/usr/bin/calamares and exec.allow_gui=true, and this image's
# 49-liveuser-nopasswd.rules returns YES for liveuser, so there is no prompt.
# sudo is the fallback -- live-config grants liveuser NOPASSWD: ALL.
grep -q "systemd.unit=solvionyx-installer.target" /proc/cmdline 2>/dev/null || exit 0

if command -v pkexec >/dev/null 2>&1; then
    exec pkexec /usr/bin/calamares
fi
exec sudo -E /usr/bin/calamares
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

# 3) ENSURE BASH + RUNTIME DIRS (live-config will create liveuser dynamically)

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
# Pick the NEWEST kernel, not the alphabetically-first one. `head -n1` selected
# 6.1.0-50 even though linux-image-amd64 targets 6.1.0-52, and globbing the
# initrd independently meant the kernel/initrd pair could drift apart.
VMLINUX="$(ls "$CHROOT_DIR"/boot/vmlinuz-* 2>/dev/null | sort -V | tail -n1 || true)"
[ -n "$VMLINUX" ] || fail "Kernel image not found in chroot"
KERNEL_VER="${VMLINUX##*/vmlinuz-}"
# Derive the initrd from that exact version so the two can never mismatch.
INITRD="$CHROOT_DIR/boot/initrd.img-$KERNEL_VER"
[ -f "$INITRD" ] || INITRD=""

# Generate initrd if not present (chroot environment doesn't auto-generate)
if [ -z "$INITRD" ]; then
  log "Initrd not found for $KERNEL_VER, generating manually..."
  sudo chroot "$CHROOT_DIR" /bin/bash -c "DEBIAN_FRONTEND=noninteractive mkinitramfs -o /boot/initrd.img-$KERNEL_VER $KERNEL_VER" || fail "Failed to generate initrd"
  INITRD="$CHROOT_DIR/boot/initrd.img-$KERNEL_VER"
fi

[ -f "$INITRD" ] || fail "Initrd image not found in chroot after generation attempt"

log "Shipping kernel $KERNEL_VER with its matching initrd"

cp "$VMLINUX" "$LIVE_DIR/vmlinuz"
cp "$INITRD" "$LIVE_DIR/initrd.img"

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

# NOTE: `-e boot` was removed here, deliberately.
#
# Excluding /boot is fine for the LIVE session, which boots from /live/vmlinuz
# on the ISO -- but the installer unpacks this same squashfs onto the target.
# With /boot excluded the installed system had no kernel and no initramfs, so
# grub-mkconfig correctly produced ZERO menu entries and the machine booted to
# a GRUB menu offering only "UEFI Firmware Settings". Verified by mounting the
# installed disk: /boot contained just efi/ and grub/.
# Costs ~100 MB of ISO size; without it the installed system cannot boot.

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
# EFI FILES (shim + grub)
###############################################################################
log "Placing EFI bootloaders"

SHIM_CANDIDATES=(
  "$CHROOT_DIR/usr/lib/shim/shimx64.efi.signed"
  "$CHROOT_DIR/usr/lib/shim/shimx64.efi"
  "/usr/lib/shim/shimx64.efi.signed"
  "/usr/lib/shim/shimx64.efi"
)
SHIM_EFI=""
for c in "${SHIM_CANDIDATES[@]}"; do
  [ -f "$c" ] && SHIM_EFI="$c" && break
done
[ -n "$SHIM_EFI" ] || fail "shimx64.efi(.signed) not found"
cp "$SHIM_EFI" "$ISO_DIR/EFI/BOOT/BOOTX64.EFI"

GRUB_EFI_CANDIDATES=(
  "$CHROOT_DIR/usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed"
  "$CHROOT_DIR/usr/lib/grub/x86_64-efi/grubx64.efi"
  "/usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed"
  "/usr/lib/grub/x86_64-efi/grubx64.efi"
)
GRUB_EFI=""
for c in "${GRUB_EFI_CANDIDATES[@]}"; do
  [ -f "$c" ] && GRUB_EFI="$c" && break
done
[ -n "$GRUB_EFI" ] || fail "GRUB EFI binary not found (grubx64.efi)"
cp "$GRUB_EFI" "$ISO_DIR/EFI/BOOT/grubx64.efi"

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
# GRUB CONFIG — Boot-safe
###############################################################################
cat > "$ISO_DIR/EFI/BOOT/grub.cfg" <<'EOF'
set timeout=6
set default=0

insmod all_video
insmod gfxterm
terminal_output gfxterm

set menu_color_normal=white/black
set menu_color_highlight=black/light-gray

function solvionyx_banner {
  echo ""
  echo "============================================================"
  echo "                 Solvionyx OS Aurora"
  echo "           The Engine Behind the Vision"
  echo "============================================================"
  echo ""
}

menuentry "Try Solvionyx OS Aurora (Live)" {
  solvionyx_banner
  linux /live/vmlinuz boot=live components username=liveuser nopasswdlogin quiet splash
  initrd /live/initrd.img
}

menuentry "Install Solvionyx OS Aurora (Installer Only)" {
  solvionyx_banner
  linux /live/vmlinuz boot=live components username=liveuser nopasswdlogin quiet splash systemd.unit=solvionyx-installer.target
  initrd /live/initrd.img
}

menuentry "Recovery Mode (Safe Graphics)" {
  solvionyx_banner
  linux /live/vmlinuz boot=live components username=liveuser nopasswdlogin nomodeset
  initrd /live/initrd.img
}

menuentry "Recovery Mode (NVIDIA Safe)" {
  solvionyx_banner
  linux /live/vmlinuz boot=live components username=liveuser nopasswdlogin nomodeset nouveau.modeset=0 modprobe.blacklist=nouveau,nvidiafb
  initrd /live/initrd.img
}

menuentry "Recovery Mode (AMD Safe)" {
  solvionyx_banner
  linux /live/vmlinuz boot=live components username=liveuser nopasswdlogin nomodeset amdgpu.modeset=0 radeon.modeset=0
  initrd /live/initrd.img
}

menuentry "Install (TTY Fallback)" {
  solvionyx_banner
  linux /live/vmlinuz boot=live components username=liveuser nopasswdlogin systemd.unit=multi-user.target nomodeset
  initrd /live/initrd.img
}
EOF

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
 