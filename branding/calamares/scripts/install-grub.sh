#!/bin/bash
set -e

# --- Argument: TARGET_ROOT passed as @@ROOT@@ from Calamares ---
TARGET_ROOT="$1"

if [ -z "$TARGET_ROOT" ]; then
  echo "[install-grub] No argument provided, auto-detecting Calamares root mount point..."
  TARGET_ROOT=$(mount | grep 'calamares-root' | grep 'ext4' | head -1 | awk '{print $3}')
fi

if [ -z "$TARGET_ROOT" ]; then
  echo "[install-grub] ERROR: No target mount point found"
  mount | grep -E 'sda|calamares'
  exit 1
fi

echo "[install-grub] TARGET_ROOT: $TARGET_ROOT"

if ! mountpoint -q "$TARGET_ROOT"; then
  echo "[install-grub] ERROR: $TARGET_ROOT is not a mounted partition"
  exit 1
fi

if [ ! -d /sys/firmware/efi ]; then
  echo "[install-grub] ERROR: Not running in UEFI mode"
  exit 1
fi
echo "[install-grub] UEFI mode confirmed"

# --- Cleanup: unmount bind mounts on exit (reverse order) ---
BIND_MOUNTS=()
cleanup() {
  echo "[install-grub] Cleaning up bind mounts..."
  for (( i=${#BIND_MOUNTS[@]}-1; i>=0; i-- )); do
    umount "${BIND_MOUNTS[$i]}" 2>/dev/null || true
  done
}
trap cleanup EXIT

# ============================================================
# Step 1: Bind-mount virtual filesystems into TARGET_ROOT
# ============================================================
for fs in dev dev/pts proc sys run; do
  mkdir -p "$TARGET_ROOT/$fs"
  if ! mountpoint -q "$TARGET_ROOT/$fs" 2>/dev/null; then
    mount --bind "/$fs" "$TARGET_ROOT/$fs"
    BIND_MOUNTS+=("$TARGET_ROOT/$fs")
    echo "[install-grub] Bound /$fs"
  fi
done

# efivarfs — required for grub-install to write NVRAM entries
if [ -d /sys/firmware/efi/efivars ]; then
  mkdir -p "$TARGET_ROOT/sys/firmware/efi/efivars"
  if ! mountpoint -q "$TARGET_ROOT/sys/firmware/efi/efivars" 2>/dev/null; then
    mount -t efivarfs efivarfs "$TARGET_ROOT/sys/firmware/efi/efivars" 2>/dev/null || true
    BIND_MOUNTS+=("$TARGET_ROOT/sys/firmware/efi/efivars")
  fi
fi

# Ensure EFI partition is mounted inside the chroot view
mkdir -p "$TARGET_ROOT/boot/efi"
chroot "$TARGET_ROOT" mount /dev/sda1 /boot/efi 2>/dev/null || true

if mountpoint -q "$TARGET_ROOT/boot/efi"; then
  echo "[install-grub] EFI partition confirmed at $TARGET_ROOT/boot/efi"
else
  echo "[install-grub] ERROR: EFI partition not mounted at $TARGET_ROOT/boot/efi"
  mount | grep calamares
  exit 1
fi

# ============================================================
# Step 2: Write clean /etc/default/grub
# GRUB_DISABLE_OS_PROBER=true is the key line — stops 30_os-prober scanning CD-ROM
# ============================================================
echo "[install-grub] Writing /etc/default/grub..."
cat > "$TARGET_ROOT/etc/default/grub" <<'GRUBEOF'
GRUB_DEFAULT=0
GRUB_TIMEOUT=10
GRUB_DISTRIBUTOR="Solvionyx"
GRUB_CMDLINE_LINUX_DEFAULT="quiet vmwgfx.vgpu10=0"
GRUB_CMDLINE_LINUX=""
GRUB_DISABLE_OS_PROBER=true
GRUB_DISABLE_RECOVERY=false
GRUBEOF
echo "[install-grub] /etc/default/grub written"

# ============================================================
# Step 3: Disable bad grub.d scripts — 30_os-prober and 05_debian_theme
# These are the ONLY scripts that produce bad grub.cfg content.
# 10_linux is kept — it generates the correct menuentry with root=UUID=
# ============================================================
chmod -x "$TARGET_ROOT/etc/grub.d/30_os-prober"   2>/dev/null || true
chmod -x "$TARGET_ROOT/etc/grub.d/05_debian_theme" 2>/dev/null || true
echo "[install-grub] Disabled 30_os-prober and 05_debian_theme"

# Delete theme assets so even if scripts ran they'd find nothing
rm -rf "$TARGET_ROOT/boot/grub/themes/"
rm -rf "$TARGET_ROOT/usr/share/grub/themes/"
rm -rf "$TARGET_ROOT/usr/share/desktop-base/grub-themes/"
rm -rf "$TARGET_ROOT/usr/share/images/desktop-base/"

# ============================================================
# Step 4: Null out zz-update-grub so update-initramfs cannot
# trigger update-grub and overwrite our grub.cfg later on
# ============================================================
for hook in "$TARGET_ROOT/etc/kernel/postinst.d/zz-update-grub" \
            "$TARGET_ROOT/etc/kernel/postrm.d/zz-update-grub"; do
  if [ -f "$hook" ]; then
    printf '#!/bin/sh\nexit 0\n' > "$hook"
    chmod +x "$hook"
    echo "[install-grub] Nulled: $hook"
  fi
done

# ============================================================
# Step 5: Check kernel and critical system binaries exist
# ============================================================
if ! ls "$TARGET_ROOT/boot/vmlinuz-"* >/dev/null 2>&1; then
  echo "[install-grub] FATAL: No kernel in $TARGET_ROOT/boot/"
  ls -la "$TARGET_ROOT/boot/" || true
  exit 1
fi

# Verify systemd is present — if unpackfs failed silently the installed system
# would be missing PID 1 and panic immediately with exitcode=0x00000200.
if [ ! -f "$TARGET_ROOT/lib/systemd/systemd" ] && \
   [ ! -f "$TARGET_ROOT/usr/lib/systemd/systemd" ]; then
  echo "[install-grub] FATAL: systemd is missing from target — unpackfs may have failed"
  echo "[install-grub] Contents of $TARGET_ROOT/lib/:"
  ls "$TARGET_ROOT/lib/" 2>/dev/null || true
  exit 1
fi
echo "[install-grub] ✓ systemd present in target"
KERNEL_PATH=$(ls -1 "$TARGET_ROOT/boot/vmlinuz-"* | sort -V | tail -1)
KERNEL_NAME=$(basename "$KERNEL_PATH")
KERNEL_VER="${KERNEL_NAME#vmlinuz-}"
INITRD_NAME="initrd.img-${KERNEL_VER}"
echo "[install-grub] Kernel: $KERNEL_NAME   Initrd: $INITRD_NAME"

# ============================================================
# Step 6: Run standard grub-install
# Uses the pre-built signed grub binary from grub-efi-amd64-signed.
# NO grub-mkimage — the standard signed binary is reliable and works
# with VirtualBox EFI without any UUID embedding issues.
# ============================================================
echo "[install-grub] Running grub-install..."
# --no-nvram: skip NVRAM write (shim already registered it; efivarfs may be read-only in chroot)
# --force-extra-removable: also writes to EFI/BOOT/BOOTX64.EFI as fallback
chroot "$TARGET_ROOT" grub-install \
  --target=x86_64-efi \
  --efi-directory=/boot/efi \
  --bootloader-id=Solvionyx \
  --force-extra-removable \
  --no-nvram \
  --recheck 2>&1 || {
    echo "[install-grub] WARNING: grub-install failed with --no-nvram, retrying without it..."
    chroot "$TARGET_ROOT" grub-install \
      --target=x86_64-efi \
      --efi-directory=/boot/efi \
      --bootloader-id=Solvionyx \
      --force-extra-removable \
      --recheck 2>&1
  }
echo "[install-grub] grub-install complete"

# ============================================================
# Step 7: Extract root UUID from fstab and write grub.cfg manually.
#
# WHY MANUAL: update-grub relies on grub-probe which needs /dev/disk/by-uuid/
# to exist inside the bind-chroot at install time. If udev hasn't populated
# those symlinks, grub-probe can fail or return an empty UUID, producing a
# broken grub.cfg with an unresolvable root= parameter.
#
# Calamares' fstab module writes /etc/fstab BEFORE this script runs (see
# settings.conf sequence: fstab → ... → shellprocess@install-grub).
# We read the UUID for the root filesystem directly from fstab — it is
# definitively correct because it comes from blkid on the actual partition.
# ============================================================

echo "[install-grub] Extracting root UUID from fstab..."
FSTAB="$TARGET_ROOT/etc/fstab"
if [ ! -f "$FSTAB" ]; then
  echo "[install-grub] FATAL: $FSTAB not found — fstab module did not run"
  exit 1
fi
echo "[install-grub] === fstab content ==="
cat "$FSTAB"
echo "[install-grub] === end fstab ==="

# Extract UUID for the root partition (the line with " / " and ext4/btrfs/xfs)
ROOT_UUID=$(grep -E '^\s*UUID=[a-f0-9-]+\s+/\s' "$FSTAB" \
  | head -1 \
  | awk '{print $1}' \
  | sed 's/UUID=//')
if [ -z "$ROOT_UUID" ]; then
  # Fallback: try PARTUUID or /dev/sdX format from fstab
  ROOT_DEV=$(grep -E '\s+/\s' "$FSTAB" | grep -v '^#' | head -1 | awk '{print $1}')
  echo "[install-grub] WARNING: No UUID= root in fstab, found: $ROOT_DEV"
  ROOT_PARAM="$ROOT_DEV"
else
  ROOT_PARAM="UUID=${ROOT_UUID}"
  echo "[install-grub] ✓ Root UUID from fstab: $ROOT_UUID"
fi

# Also try update-grub for comparison / fallback grub.cfg, but do not rely on it
echo "[install-grub] Running update-grub (for comparison only)..."
chroot "$TARGET_ROOT" update-grub 2>&1 || true
echo "[install-grub] === update-grub generated grub.cfg ==="
cat "$TARGET_ROOT/boot/grub/grub.cfg" 2>/dev/null || echo "(empty)"
echo "[install-grub] === end update-grub grub.cfg ==="

# Write a stub grub.cfg onto the EFI partition so the GRUB EFI binary can
# always find the main config.  Without this, GRUB drops to the rescue shell
# because its prefix points to the EFI partition directory but grub.cfg only
# exists on the root partition at /boot/grub/grub.cfg.
if [ -n "$ROOT_UUID" ]; then
  for efi_cfg_dir in \
      "$TARGET_ROOT/boot/efi/EFI/Solvionyx" \
      "$TARGET_ROOT/boot/efi/EFI/BOOT"; do
    mkdir -p "$efi_cfg_dir"
    cat > "$efi_cfg_dir/grub.cfg" <<EFISTUB
# Solvionyx EFI stub — redirects to /boot/grub/grub.cfg on root partition
search.fs_uuid ${ROOT_UUID} root
set prefix=(\${root})/boot/grub
configfile (\${root})/boot/grub/grub.cfg
EFISTUB
    echo "[install-grub] ✓ EFI stub grub.cfg written: $efi_cfg_dir/grub.cfg"
  done
fi

# Now write a GUARANTEED-CORRECT grub.cfg using the fstab UUID.
# This overwrites whatever update-grub produced.
echo "[install-grub] Writing authoritative grub.cfg from fstab UUID..."
mkdir -p "$TARGET_ROOT/boot/grub"

# Build the search line based on whether we have a UUID or just device path
if [ -n "$ROOT_UUID" ]; then
  GRUB_SEARCH_LINE="search --no-floppy --fs-uuid --set=root ${ROOT_UUID}"
else
  # No UUID in fstab — skip the search command, GRUB will use the device from grub-install embed
  GRUB_SEARCH_LINE="# root device: ${ROOT_DEV}"
fi

cat > "$TARGET_ROOT/boot/grub/grub.cfg" <<GRUBCFG
# Solvionyx OS GRUB config — generated by install-grub.sh (Build 144+)
# root=${ROOT_PARAM} extracted from /etc/fstab at install time.

set default=0
set timeout=10

insmod part_gpt
insmod ext2
insmod gzio

${GRUB_SEARCH_LINE}

menuentry "Solvionyx OS" {
        insmod part_gpt
        insmod ext2
        linux   /boot/vmlinuz-${KERNEL_VER} root=${ROOT_PARAM} ro quiet rootwait rootfstype=ext4 vmwgfx.vgpu10=0
        initrd  /boot/initrd.img-${KERNEL_VER}
}

menuentry "Solvionyx OS (recovery mode)" {
        insmod part_gpt
        insmod ext2
        linux   /boot/vmlinuz-${KERNEL_VER} root=${ROOT_PARAM} ro single rootwait rootfstype=ext4 vmwgfx.vgpu10=0
        initrd  /boot/initrd.img-${KERNEL_VER}
}
GRUBCFG

echo "[install-grub] === Final authoritative grub.cfg ==="
cat "$TARGET_ROOT/boot/grub/grub.cfg"
echo "[install-grub] === end grub.cfg ==="

# ============================================================
# Step 8: Verify grub.cfg has no bad content
# ============================================================
BAD=0
if grep -q "boot=live" "$TARGET_ROOT/boot/grub/grub.cfg" 2>/dev/null; then
  echo "[install-grub] FATAL: grub.cfg has boot=live — kernel would panic"
  BAD=1
fi
if ! grep -q "vmlinuz" "$TARGET_ROOT/boot/grub/grub.cfg" 2>/dev/null; then
  echo "[install-grub] FATAL: grub.cfg has no kernel entry"
  BAD=1
fi
if [ -z "$ROOT_UUID" ] && [ -z "$ROOT_DEV" ]; then
  echo "[install-grub] FATAL: could not determine root device from fstab"
  BAD=1
fi
[ "$BAD" = "1" ] && exit 1
echo "[install-grub] ✓ grub.cfg verified clean (root=${ROOT_PARAM})"

# ============================================================
# Step 9: Verify initramfs is clean — only rebuild if live-boot hooks found.
# The builder already purged live-boot and rebuilt a clean initramfs into the
# squashfs. Unconditionally deleting + rebuilding here has caused broken
# initramfs in prior builds. Instead: SCAN first, rebuild only if needed.
# ============================================================

# Always write BOOT=local and MODULES=most as belt-and-suspenders
# (harmless no-op if initramfs is already clean; needed if rebuilding)
mkdir -p "$TARGET_ROOT/etc/initramfs-tools/conf.d"
printf 'COMPRESS=gzip\nBOOT=local\n' > "$TARGET_ROOT/etc/initramfs-tools/conf.d/solvionyx.conf"
printf 'MODULES=most\n' > "$TARGET_ROOT/etc/initramfs-tools/conf.d/driver-fix.conf"
rm -f "$TARGET_ROOT/etc/initramfs-tools/conf.d/live-boot.conf"
rm -f "$TARGET_ROOT/usr/share/initramfs-tools/conf.d/live-boot.conf"
echo "[install-grub] ✓ BOOT=local + MODULES=most conf written"

# Scan the existing initramfs for live-boot hooks
INITRD_NEEDS_REBUILD=0
INITRD_FILE=$(ls -t "$TARGET_ROOT/boot/initrd.img-"* 2>/dev/null | head -n1)
if [ -z "$INITRD_FILE" ]; then
  echo "[install-grub] No initramfs found — will build from scratch"
  INITRD_NEEDS_REBUILD=1
else
  echo "[install-grub] Scanning initramfs: $INITRD_FILE"
  ls -lh "$INITRD_FILE"
  # Use python3 to find the gzip main section (Debian initramfs starts with
  # an uncompressed microcode cpio, then a gzip-compressed main cpio —
  # plain "zcat | cpio" only sees the early microcode section and returns
  # false-clean results even when live-boot hooks are present in main section)
  LIVE_FOUND=0
  if command -v python3 >/dev/null 2>&1; then
    LIVE_FOUND=$(python3 - "$INITRD_FILE" <<'PYSCAN'
import sys, gzip, subprocess
data = open(sys.argv[1], "rb").read()
# Find the TRAILER!!! at the end of the first (microcode) cpio section
t = data.find(b"TRAILER!!!")
if t != -1:
    # Scan for gzip magic after the trailer, aligned to 512-byte boundary
    search_start = t + 10
    aligned = ((search_start + 511) // 512) * 512
    for off in range(aligned, min(aligned + 4096, len(data) - 2)):
        if data[off:off+2] == b"\x1f\x8b":
            try:
                d = gzip.decompress(data[off:])
                r = subprocess.run(["cpio", "-t"], input=d, capture_output=True)
                entries = r.stdout.decode()
                if "scripts/live" in entries or "hooks/live" in entries:
                    print(1)
                else:
                    print(0)
            except Exception:
                print(0)
            sys.exit()
print(0)
PYSCAN
    ) 2>/dev/null || LIVE_FOUND=0
  else
    # Fallback: old zcat|cpio method (unreliable on multi-section initramfs)
    if zcat "$INITRD_FILE" 2>/dev/null | cpio -t 2>/dev/null | grep -q "scripts/live\|hooks/live"; then
      LIVE_FOUND=1
    fi
  fi
  if [ "$LIVE_FOUND" = "1" ]; then
    echo "[install-grub] WARNING: initramfs has live-boot scripts — rebuilding"
    INITRD_NEEDS_REBUILD=1
  else
    echo "[install-grub] ✓ initramfs is clean (no live-boot scripts) — keeping squashfs version"
  fi
fi

if [ "$INITRD_NEEDS_REBUILD" = "1" ]; then
  echo "[install-grub] Purging live-boot packages..."
  chroot "$TARGET_ROOT" apt-get remove --purge -y \
    live-boot live-boot-initramfs-tools live-boot-doc \
    live-config live-config-systemd live-tools \
    2>/dev/null || true
  chroot "$TARGET_ROOT" apt-get autoremove --purge -y 2>/dev/null || true

  # Belt-and-suspenders file cleanup
  find "$TARGET_ROOT/usr/share/initramfs-tools/" -name '*live*' -delete 2>/dev/null || true
  find "$TARGET_ROOT/etc/initramfs-tools/scripts/" -name '*live*' -delete 2>/dev/null || true

  # Delete old initramfs and rebuild clean
  rm -f "$TARGET_ROOT/boot/initrd.img-"*
  echo "[install-grub] Rebuilding initramfs via mkinitramfs..."
  for kver in $(ls "$TARGET_ROOT/boot/vmlinuz-"* 2>/dev/null | sed 's|.*/vmlinuz-||' | sort -V); do
    chroot "$TARGET_ROOT" mkinitramfs -o "/boot/initrd.img-${kver}" "$kver" \
      && echo "[install-grub] ✓ initrd.img-${kver} built" \
      || echo "[install-grub] WARNING: mkinitramfs failed for ${kver}"
  done

  # Verify initramfs was produced
  if ! ls "$TARGET_ROOT/boot/initrd.img-"* >/dev/null 2>&1; then
    echo "[install-grub] FATAL: initrd.img not created — system cannot boot!"
    exit 1
  fi

  # Final scan — FATAL if live-boot still present after rebuild
  INITRD_FILE=$(ls -t "$TARGET_ROOT/boot/initrd.img-"* 2>/dev/null | head -n1)
  POST_LIVE=$(python3 - "$INITRD_FILE" <<'PYSCAN2'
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
                print(1 if ("scripts/live" in entries or "hooks/live" in entries) else 0)
            except Exception:
                print(0)
            sys.exit()
print(0)
PYSCAN2
  ) 2>/dev/null || POST_LIVE=0
  if [ "$POST_LIVE" = "1" ]; then
    echo "[install-grub] FATAL: initramfs STILL has live-boot scripts after rebuild!"
    exit 1
  fi
  echo "[install-grub] ✓ Rebuilt initramfs verified: no live-boot scripts"
else
  ls -lh "$TARGET_ROOT/boot/initrd.img-"*
  echo "[install-grub] ✓ initramfs present and clean"
fi

# ============================================================
# Step 10: Create root-level symlinks vmlinuz / initrd.img
# GRUB's 10_linux and some fallback bootloaders rely on these
# symlinks at / to find the latest kernel even if naming changes.
# ============================================================
LATEST_VMLINUZ=$(ls -t "$TARGET_ROOT/boot/vmlinuz-"* 2>/dev/null | head -n1)
LATEST_INITRD=$(ls -t "$TARGET_ROOT/boot/initrd.img-"* 2>/dev/null | head -n1)
if [ -n "$LATEST_VMLINUZ" ]; then
  ln -sf "${LATEST_VMLINUZ#$TARGET_ROOT}" "$TARGET_ROOT/vmlinuz"
  echo "[install-grub] ✓ Symlink: /vmlinuz -> ${LATEST_VMLINUZ#$TARGET_ROOT}"
fi
if [ -n "$LATEST_INITRD" ]; then
  ln -sf "${LATEST_INITRD#$TARGET_ROOT}" "$TARGET_ROOT/initrd.img"
  echo "[install-grub] ✓ Symlink: /initrd.img -> ${LATEST_INITRD#$TARGET_ROOT}"
fi

# ============================================================
# Step 11: Refresh grub.cfg with final kernel/initrd paths.
# Step 9 may have rebuilt the initramfs for a different kernel version.
# Re-write the grub.cfg with the most up-to-date kernel/initrd paths.
# ============================================================
FINAL_VMLINUZ=$(ls -t "$TARGET_ROOT/boot/vmlinuz-"* 2>/dev/null | head -n1)
FINAL_KVER="${FINAL_VMLINUZ##*/vmlinuz-}"

echo "[install-grub] Re-writing grub.cfg for final kernel: $FINAL_KVER"
cat > "$TARGET_ROOT/boot/grub/grub.cfg" <<GRUBCFG_FINAL
# Solvionyx OS GRUB config — generated by install-grub.sh (Build 144+)
# root=${ROOT_PARAM} extracted from /etc/fstab at install time.

set default=0
set timeout=10

insmod part_gpt
insmod ext2
insmod gzio

${GRUB_SEARCH_LINE}

menuentry "Solvionyx OS" {
        insmod part_gpt
        insmod ext2
        linux   /boot/vmlinuz-${FINAL_KVER} root=${ROOT_PARAM} ro quiet rootwait rootfstype=ext4 vmwgfx.vgpu10=0
        initrd  /boot/initrd.img-${FINAL_KVER}
}

menuentry "Solvionyx OS (recovery mode)" {
        insmod part_gpt
        insmod ext2
        linux   /boot/vmlinuz-${FINAL_KVER} root=${ROOT_PARAM} ro single rootwait rootfstype=ext4 vmwgfx.vgpu10=0
        initrd  /boot/initrd.img-${FINAL_KVER}
}
GRUBCFG_FINAL

echo "[install-grub] === Final grub.cfg ==="
cat "$TARGET_ROOT/boot/grub/grub.cfg"
echo "[install-grub] === end grub.cfg ==="

# Refresh EFI stub grub.cfg with final kernel version too
if [ -n "$ROOT_UUID" ]; then
  for efi_cfg_dir in \
      "$TARGET_ROOT/boot/efi/EFI/Solvionyx" \
      "$TARGET_ROOT/boot/efi/EFI/BOOT"; do
    [ -d "$efi_cfg_dir" ] || mkdir -p "$efi_cfg_dir"
    cat > "$efi_cfg_dir/grub.cfg" <<EFISTUB2
# Solvionyx EFI stub — redirects to /boot/grub/grub.cfg on root partition
search.fs_uuid ${ROOT_UUID} root
set prefix=(\${root})/boot/grub
configfile (\${root})/boot/grub/grub.cfg
EFISTUB2
  done
  echo "[install-grub] ✓ EFI stub grub.cfg refreshed"
fi

# ============================================================
# Step 12: GDM / environment setup — UNCONDITIONAL
# These files must be written regardless of whether the user's
# home directory exists yet (timing with Calamares create-user).
# ============================================================

# --- 12a: System-wide X session env script ---
# /etc/X11/Xsession.d/ scripts run inside EVERY X session startup,
# before gnome-shell. This is the most reliable way to inject env vars —
# independent of PAM timing, /etc/gdm3/environment support, or home dir.
mkdir -p "$TARGET_ROOT/etc/X11/Xsession.d"
cat > "$TARGET_ROOT/etc/X11/Xsession.d/99-solvionyx-env" <<'XSESSIOND'
# Solvionyx OS — software rendering + X11 backend (VirtualBox safe)
export LIBGL_ALWAYS_SOFTWARE=1
export GDK_BACKEND=x11
export CLUTTER_BACKEND=x11
export XDG_SESSION_TYPE=x11
export QT_QPA_PLATFORM=xcb
XSESSIOND
chmod +x "$TARGET_ROOT/etc/X11/Xsession.d/99-solvionyx-env"
echo "[install-grub] ✓ /etc/X11/Xsession.d/99-solvionyx-env written"

# --- 12b: /etc/gdm3/environment ---
mkdir -p "$TARGET_ROOT/etc/gdm3"
cat > "$TARGET_ROOT/etc/gdm3/environment" <<'GDMENV'
LIBGL_ALWAYS_SOFTWARE=1
GDK_BACKEND=x11
CLUTTER_BACKEND=x11
XDG_SESSION_TYPE=x11
QT_QPA_PLATFORM=xcb
GDMENV
echo "[install-grub] ✓ /etc/gdm3/environment written"

# --- 12c: /etc/gdm3/daemon.conf ---
cat > "$TARGET_ROOT/etc/gdm3/daemon.conf" <<'GDMDAEMON'
[daemon]
WaylandEnable=false
GDMDAEMON
# Belt-and-suspenders: sed in case file was already present with commented line
sed -i 's/#\s*WaylandEnable\s*=\s*false/WaylandEnable=false/g' \
  "$TARGET_ROOT/etc/gdm3/daemon.conf" 2>/dev/null || true
echo "[install-grub] ✓ /etc/gdm3/daemon.conf written (WaylandEnable=false)"

# --- 12d: /etc/environment — append missing rendering vars ---
for kv in "LIBGL_ALWAYS_SOFTWARE=1" "GDK_BACKEND=x11" "CLUTTER_BACKEND=x11" \
           "XDG_SESSION_TYPE=x11" "QT_QPA_PLATFORM=xcb"; do
  key="${kv%%=*}"
  grep -q "^${key}=" "$TARGET_ROOT/etc/environment" 2>/dev/null \
    || echo "$kv" >> "$TARGET_ROOT/etc/environment"
done
echo "[install-grub] ✓ /etc/environment rendering vars confirmed"

# --- 12e: Resolve installed username ---
# Try home directory first; fall back to /etc/passwd uid>=1000
FIRST_HOME=$(ls "$TARGET_ROOT/home" 2>/dev/null | grep -v '^liveuser$' | head -n1)
if [ -z "$FIRST_HOME" ]; then
  FIRST_HOME=$(awk -F: '$3 >= 1000 && $1 != "liveuser" && $1 != "nobody" {print $1}' \
    "$TARGET_ROOT/etc/passwd" 2>/dev/null | head -1)
  if [ -n "$FIRST_HOME" ]; then
    echo "[install-grub] NOTE: /home/$FIRST_HOME not found; using passwd fallback"
    mkdir -p "$TARGET_ROOT/home/$FIRST_HOME"
  fi
fi

# --- 12f: GDM custom.conf with autologin ---
# Written unconditionally using FIRST_HOME (may be empty string if no user yet,
# in which case autologin is disabled but WaylandEnable=false is still correct).
AUTOLOGIN_LINE=""
if [ -n "$FIRST_HOME" ]; then
  AUTOLOGIN_LINE="AutomaticLogin=${FIRST_HOME}"
fi
cat > "$TARGET_ROOT/etc/gdm3/custom.conf" <<GDMCF
[daemon]
AutomaticLoginEnable=${FIRST_HOME:+true}${FIRST_HOME:-false}
${AUTOLOGIN_LINE}
InitialSetupEnable=false
WaylandEnable=false

[security]

[xdmcp]

[chooser]

[greeter]
LogoFile=/usr/share/pixmaps/solvionyx.png

[debug]
GDMCF
echo "[install-grub] ✓ gdm3/custom.conf: autologin=${FIRST_HOME:-NONE}, WaylandEnable=false"

# --- 12g: User-specific setup (requires FIRST_HOME) ---
if [ -n "$FIRST_HOME" ]; then
  echo "[install-grub] Setting up user: $FIRST_HOME"

  # AccountsService — forces GDM to use gnome (Xorg) session for this user
  mkdir -p "$TARGET_ROOT/var/lib/AccountsService/users"
  cat > "$TARGET_ROOT/var/lib/AccountsService/users/$FIRST_HOME" <<ACCT
[User]
Session=gnome
XSession=gnome
SystemAccount=false
ACCT
  echo "[install-grub] ✓ AccountsService: Session=gnome for $FIRST_HOME"

  # gnome-initial-setup-done — prevents first-login setup wizard from running
  mkdir -p "$TARGET_ROOT/home/$FIRST_HOME/.config"
  echo "yes" > "$TARGET_ROOT/home/$FIRST_HOME/.config/gnome-initial-setup-done"
  echo "[install-grub] ✓ gnome-initial-setup-done written for $FIRST_HOME"

  # ~/.xprofile — sourced by /etc/X11/Xsession before gnome-shell
  cat > "$TARGET_ROOT/home/$FIRST_HOME/.xprofile" <<'XPROFILE'
export LIBGL_ALWAYS_SOFTWARE=1
export GDK_BACKEND=x11
export CLUTTER_BACKEND=x11
export XDG_SESSION_TYPE=x11
export QT_QPA_PLATFORM=xcb
XPROFILE
  echo "[install-grub] ✓ ~/.xprofile written for $FIRST_HOME"

  # Ownership — look up the real UID/GID from /etc/passwd (not hardcoded)
  # liveuser takes UID 1000; installed user gets UID 1001
  FIRST_HOME_UID=$(awk -F: -v u="$FIRST_HOME" '$1==u {print $3}' "$TARGET_ROOT/etc/passwd" 2>/dev/null)
  FIRST_HOME_GID=$(awk -F: -v u="$FIRST_HOME" '$1==u {print $4}' "$TARGET_ROOT/etc/passwd" 2>/dev/null)
  FIRST_HOME_UID=${FIRST_HOME_UID:-1001}
  FIRST_HOME_GID=${FIRST_HOME_GID:-1001}
  chroot "$TARGET_ROOT" chown -R "${FIRST_HOME_UID}:${FIRST_HOME_GID}" "/home/$FIRST_HOME" 2>/dev/null || true
  echo "[install-grub] ✓ /home/$FIRST_HOME ownership set to ${FIRST_HOME_UID}:${FIRST_HOME_GID}"
else
  echo "[install-grub] WARNING: No installed user found — skipping user-specific setup"
fi

# ============================================================
# Step 12h: First-boot fix service
# GDM regenerates /etc/gdm3/custom.conf on first real boot, reverting
# WaylandEnable to commented-out (Wayland enabled).  This one-shot
# systemd service runs BEFORE gdm.service on the very first boot to:
#   1. Re-apply sed to both custom.conf and daemon.conf
#   2. Ensure WaylandEnable=false is present even if regenerated
#   3. Re-chown user home (final ownership guarantee)
#   4. Re-write gnome-initial-setup-done
# The service deletes itself after running so it never runs again.
# ============================================================
echo "[install-grub] Installing first-boot fix service..."
mkdir -p "$TARGET_ROOT/usr/lib/solvionyx"
cat > "$TARGET_ROOT/usr/lib/solvionyx/first-boot-fix.sh" <<'FBFIX'
#!/bin/bash
# Solvionyx first-boot fix — runs ONCE before GDM, then self-disables.
# Does NOT use set -e so partial failures never block GDM from starting.

# 1. Fix GDM Wayland in BOTH custom.conf AND daemon.conf
for F in /etc/gdm3/custom.conf /etc/gdm3/daemon.conf; do
  [ -f "$F" ] || continue
  # Uncomment '#WaylandEnable=false' or '#WaylandEnable=true'
  sed -i 's/^#\s*WaylandEnable\s*=.*/WaylandEnable=false/' "$F" 2>/dev/null || true
  # Overwrite any uncommented WaylandEnable value
  sed -i 's/^WaylandEnable\s*=.*/WaylandEnable=false/' "$F" 2>/dev/null || true
  # If still not present, inject under [daemon]
  if ! grep -q '^WaylandEnable=false' "$F" 2>/dev/null; then
    if grep -q '^\[daemon\]' "$F" 2>/dev/null; then
      sed -i '/^\[daemon\]/a WaylandEnable=false' "$F" 2>/dev/null || true
    else
      printf '\n[daemon]\nWaylandEnable=false\n' >> "$F" 2>/dev/null || true
    fi
  fi
done

# 2. Re-chown user home, write setup-done flag, remove stale auth files
USER_NAME=$(ls /home 2>/dev/null | grep -v '^liveuser$' | head -n1)
if [ -n "$USER_NAME" ]; then
  mkdir -p "/home/$USER_NAME/.config"
  touch "/home/$USER_NAME/.config/gnome-initial-setup-done"
  # Remove stale X authority files (may be root-owned from a previous failed session)
  rm -f "/home/$USER_NAME/.Xauthority" "/home/$USER_NAME/.ICEauthority" 2>/dev/null || true
  # Detect real UID/GID — liveuser is 1000, installed user is typically 1001
  USER_UID=$(id -u "$USER_NAME" 2>/dev/null) || USER_UID=1001
  USER_GID=$(id -g "$USER_NAME" 2>/dev/null) || USER_GID=1001
  chown -R "${USER_UID}:${USER_GID}" "/home/$USER_NAME" 2>/dev/null || true
  echo "[first-boot-fix] ✓ Ownership + cleanup done for $USER_NAME (uid=${USER_UID})"
fi

# 3. Self-disable so this never runs again
systemctl disable solvionyx-first-boot-fix.service 2>/dev/null || true
echo "[first-boot-fix] ✓ Service self-disabled. First-boot fix complete."
FBFIX
chmod +x "$TARGET_ROOT/usr/lib/solvionyx/first-boot-fix.sh"

# Systemd unit
mkdir -p "$TARGET_ROOT/etc/systemd/system"
cat > "$TARGET_ROOT/etc/systemd/system/solvionyx-first-boot-fix.service" <<'FBUNIT'
[Unit]
Description=Solvionyx First-Boot Fix (Wayland + Ownership)
Documentation=https://solvionyx.com
After=local-fs.target
Before=gdm.service display-manager.service
ConditionPathExists=/usr/lib/solvionyx/first-boot-fix.sh

[Service]
Type=oneshot
ExecStart=/usr/lib/solvionyx/first-boot-fix.sh
RemainAfterExit=yes
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
FBUNIT

# Enable the service (create symlink)
mkdir -p "$TARGET_ROOT/etc/systemd/system/multi-user.target.wants"
ln -sf /etc/systemd/system/solvionyx-first-boot-fix.service \
  "$TARGET_ROOT/etc/systemd/system/multi-user.target.wants/solvionyx-first-boot-fix.service"
echo "[install-grub] ✓ solvionyx-first-boot-fix.service installed and enabled"

# ============================================================
# Step 12i: Locale generation
# en_US.UTF-8 locale is NOT generated by default in the squashfs —
# only the locales package is installed. Without locale-gen, GNOME
# Terminal (and any app that calls setlocale) gets "cannot set LC_*"
# warnings and may refuse to open a shell.
# ============================================================
echo "[install-grub] Generating en_US.UTF-8 locale in installed system..."
# Ensure the locale is listed in /etc/locale.gen
if [ -f "$TARGET_ROOT/etc/locale.gen" ]; then
  # Uncomment if commented out
  sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' "$TARGET_ROOT/etc/locale.gen"
  # Add if not present at all
  grep -q 'en_US.UTF-8 UTF-8' "$TARGET_ROOT/etc/locale.gen" \
    || echo 'en_US.UTF-8 UTF-8' >> "$TARGET_ROOT/etc/locale.gen"
else
  mkdir -p "$TARGET_ROOT/etc"
  echo 'en_US.UTF-8 UTF-8' > "$TARGET_ROOT/etc/locale.gen"
fi
# Run locale-gen inside the installed root
chroot "$TARGET_ROOT" locale-gen en_US.UTF-8 2>&1 \
  && echo "[install-grub] ✓ locale-gen en_US.UTF-8 complete" \
  || echo "[install-grub] WARNING: locale-gen returned non-zero (may be harmless)"
# Write /etc/default/locale unconditionally
cat > "$TARGET_ROOT/etc/default/locale" <<'LOCEOF'
LANG=en_US.UTF-8
LANGUAGE=en_US:en
LC_ALL=en_US.UTF-8
LOCEOF
# update-locale belt-and-suspenders
chroot "$TARGET_ROOT" update-locale LANG=en_US.UTF-8 2>/dev/null || true
echo "[install-grub] ✓ /etc/default/locale written (LANG=en_US.UTF-8, LC_ALL=en_US.UTF-8)"

# ============================================================
# Step 12i-b: Override Debian-specific identity files
# /etc/debian_version shows "12.x" in neofetch / screenfetch.
# Replace with "aurora" so no Debian version leaks to users.
# Also overwrite MOTD — Debian sets a "The programs included with
# the Debian GNU/Linux system..." message on TTY login.
# ============================================================
echo "aurora" > "$TARGET_ROOT/etc/debian_version" 2>/dev/null || true
cat > "$TARGET_ROOT/etc/motd" <<'MOTD'

  Welcome to Solvionyx OS Aurora
  https://solviony.com

MOTD
chmod -x "$TARGET_ROOT"/etc/update-motd.d/* 2>/dev/null || true
echo "[install-grub] ✓ /etc/debian_version and /etc/motd overridden (Solvionyx)"

# ============================================================
# Step 12j: Disable Wayland session (nuclear / belt-and-suspenders)
# GDM3 on vmwgfx/VirtualBox MUST use X11. If the Wayland session
# desktop file exists, GDM can still start a Wayland session even
# when WaylandEnable=false in some GDM3 versions. Renaming it
# makes it physically impossible for GDM to start a Wayland session.
# ============================================================
WAYLAND_SESSION="$TARGET_ROOT/usr/share/wayland-sessions/gnome.desktop"
if [ -f "$WAYLAND_SESSION" ]; then
  mv "$WAYLAND_SESSION" "${WAYLAND_SESSION}.disabled" 2>/dev/null || true
  echo "[install-grub] ✓ Wayland session disabled (gnome.desktop renamed)"
fi

# ============================================================
# Step 12k: PAM exec session hook
# GDM3 removed PostLogin/PostSession directory support (GDM2 feature).
# The correct GDM3 mechanism is pam_exec.so in the PAM stack.
# This script runs as root in the PAM session context before the
# user's session starts — most reliable place to clean .Xauthority
# and fix ownership. Runs on every login, not just first boot.
# ============================================================
mkdir -p "$TARGET_ROOT/usr/lib/solvionyx"
cat > "$TARGET_ROOT/usr/lib/solvionyx/gdm-pam-fix.sh" <<'PAMFIX'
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

# Fix any root-owned files in home directory
find "$USER_HOME" -maxdepth 4 ! -user "$PAM_USER" \
  -exec chown "${USER_UID}:${USER_GID}" {} + 2>/dev/null || true

exit 0
PAMFIX
chmod 755 "$TARGET_ROOT/usr/lib/solvionyx/gdm-pam-fix.sh"

# Inject into GDM3 PAM stacks
for PAMF in "$TARGET_ROOT/etc/pam.d/gdm3-password" \
            "$TARGET_ROOT/etc/pam.d/gdm3-autologin"; do
  [ -f "$PAMF" ] || continue
  grep -q 'gdm-pam-fix' "$PAMF" && continue
  echo 'session optional pam_exec.so quiet /usr/lib/solvionyx/gdm-pam-fix.sh' >> "$PAMF"
  echo "[install-grub] ✓ PAM fix hook injected into $(basename $PAMF)"
done

# ============================================================
# Step 13: Ensure vboxvideo is loaded on first real boot
# The virtualbox-guest-x11 package provides the vboxvideo DRM
# driver.  Loading it early (via /etc/modules) guarantees X/GDM
# gets hardware-accelerated VBox framebuffer instead of falling
# back to fbdev/EFI GOP, which can trigger the "Oh no!" crash.
# ============================================================
echo "[install-grub] Adding vboxvideo to /etc/modules"
grep -qxF 'vboxvideo' "$TARGET_ROOT/etc/modules" 2>/dev/null \
  || echo 'vboxvideo' >> "$TARGET_ROOT/etc/modules"
mkdir -p "$TARGET_ROOT/etc/modprobe.d"
cat > "$TARGET_ROOT/etc/modprobe.d/solvionyx-vbox.conf" <<'MODEOF'
# VirtualBox VMSVGA / VBoxVGA driver
softdep drm pre: vboxvideo
options vboxvideo modeset=1
MODEOF
echo "[install-grub] ✓ vboxvideo module config written"

# ============================================================
# Step 14: Final initramfs sync
# Rebuild the initramfs to include the vboxvideo module and any
# other kernel modules installed by the post-install package set.
# Runs unconditionally — this is the installed system's initramfs,
# not the live/squashfs one.
# ============================================================
# Remove zz-solvionyx-live.conf before running update-initramfs.
# This file contains BOOT=live and sorts AFTER solvionyx.conf (which has
# BOOT=local), so it overrides BOOT to 'live'.  Without live-boot hooks,
# BOOT=live causes the initramfs to never mount root → kernel panic.
rm -f "$TARGET_ROOT/etc/initramfs-tools/conf.d/zz-solvionyx-live.conf"
sed -i 's/^BOOT=.*/BOOT=local/' "$TARGET_ROOT/etc/initramfs-tools/initramfs.conf" 2>/dev/null || true
echo "[install-grub] ✓ zz-solvionyx-live.conf removed, initramfs.conf set to BOOT=local"

echo "[install-grub] Running final update-initramfs -u -k all..."
chroot "$TARGET_ROOT" update-initramfs -u -k all 2>&1 \
  && echo "[install-grub] ✓ Final initramfs rebuild complete" \
  || echo "[install-grub] WARNING: update-initramfs returned non-zero (may be harmless)"

echo "[install-grub] === INSTALLATION COMPLETE ==="
echo "[install-grub] Kernel:  $KERNEL_NAME"
echo "[install-grub] Initrd:  $INITRD_NAME"
echo "[install-grub] EFI:     $(ls "$TARGET_ROOT/boot/efi/EFI/Solvionyx/" 2>/dev/null)"
echo "[install-grub] grub.d:  $(ls -la "$TARGET_ROOT/etc/grub.d/" 2>/dev/null)"

# ============================================================
# Step 15: Final ownership force (runs at END, after all writes)
# Belt-and-suspenders: re-chown the entire home directory one last
# time to ensure no file written above is owned by root.
# ============================================================
FINAL_USER=$(ls "$TARGET_ROOT/home" 2>/dev/null | grep -v '^liveuser$' | head -n1)
if [ -z "$FINAL_USER" ]; then
  FINAL_USER=$(awk -F: '$3 >= 1000 && $1 != "liveuser" && $1 != "nobody" {print $1}' \
    "$TARGET_ROOT/etc/passwd" 2>/dev/null | head -1)
fi
if [ -n "$FINAL_USER" ]; then
  # Look up real UID/GID — liveuser takes 1000, installed user is typically 1001
  FINAL_UID=$(awk -F: -v u="$FINAL_USER" '$1==u {print $3}' "$TARGET_ROOT/etc/passwd" 2>/dev/null)
  FINAL_GID=$(awk -F: -v u="$FINAL_USER" '$1==u {print $4}' "$TARGET_ROOT/etc/passwd" 2>/dev/null)
  FINAL_UID=${FINAL_UID:-1001}
  FINAL_GID=${FINAL_GID:-1001}
  chroot "$TARGET_ROOT" chown -R "${FINAL_UID}:${FINAL_GID}" "/home/$FINAL_USER" 2>/dev/null || true
  echo "[install-grub] ✓ Final chown -R ${FINAL_UID}:${FINAL_GID} /home/$FINAL_USER complete"
fi

# trap cleanup EXIT runs automatically
