# Solvionyx OS — Build Issue Tracker
**Calamares Version:** 3.2.61 (from Debian 12 Bookworm repos)
**VirtualBox:** EFI enabled, 8 GB RAM, 51.95 GB disk
**Build System:** WSL2 Ubuntu → `build/builder_v6_ultra.sh`

---

## BUILD 142 — CURRENT BUILD (GNOME live session fix)
**Date:** Apr 17, 2026
**Previous symptom:** Build 141 ISO boots, GRUB loads, kernel boots, but GNOME Shell immediately crashes on the live desktop with "Oh no! Something has gone wrong."

### Root Causes Found (complete audit)

| # | Severity | Bug | Fix |
|---|----------|-----|-----|
| 1 | 🔴 CRITICAL | `liveuser` Unix account never created in squashfs | Added `useradd -m liveuser` + `passwd -d` + `usermod -aG` at build time |
| 2 | 🔴 CRITICAL | `/etc/environment` overwritten by Visual Sync section, losing `CLUTTER_BACKEND=x11` and `GDK_BACKEND=x11` | All X11 display vars now included in the single authoritative `tee` write |
| 3 | 🟠 HIGH | `/etc/gdm3/custom.conf` not pre-written into squashfs — `WaylandEnable=false` only existed in a runtime service | `/etc/gdm3/custom.conf` now baked into squashfs at build time |

### Details

**Bug 1 — Missing liveuser account:**
`live-config` is intentionally purged from the squashfs (so the installed system gets a clean non-live initramfs). But `live-config` is the package that normally creates the `liveuser` account at runtime. After the purge, no `useradd liveuser` existed anywhere in the builder. GDM's `AutomaticLogin=liveuser` config pointed to a non-existent Unix user → PAM authentication failure → broken GNOME session → GNOME Shell crash.

**Bug 2 — /etc/environment overwrite:**
```
# Line ~642: GNOME Xorg section appends:
echo 'CLUTTER_BACKEND=x11' | sudo tee -a "$CHROOT_DIR/etc/environment"

# Line ~797: Visual Sync section OVERWRITES (no -a flag):
sudo tee "$CHROOT_DIR/etc/environment" >/dev/null <<EOF
AURORA_BG=...
SOLVIONYX_LOGO=...
EOF
# CLUTTER_BACKEND and GDK_BACKEND are now gone from the final squashfs
```

**Bug 3 — GDM config race:**
`solvionyx-gdm-config.service` writes `/etc/gdm3/custom.conf` at runtime before GDM starts. If the service fails or hits a systemd ordering edge case, GDM starts with its compiled-in defaults: `WaylandEnable=true`. On VirtualBox VMSVGA hardware, GNOME Wayland + vmwgfx driver = immediate GNOME Shell segfault = "Oh no!".

### What's confirmed working after Build 142 fixes
- `liveuser` account created at build time (in squashfs)
- `/etc/environment` contains `CLUTTER_BACKEND=x11`, `GDK_BACKEND=x11`, `XDG_SESSION_TYPE=x11`
- `/etc/gdm3/custom.conf` baked into squashfs with `WaylandEnable=false` + `InitialSetupEnable=false` + `AutomaticLogin=liveuser`

---

## SYSTEM NOTES (Calamares 3.2.x Behaviour — CRITICAL)

| Behaviour | Notes |
|-----------|-------|
| `args:` key in shellprocess | **UNKNOWN** — may not be supported in 3.2.x |
| `command:` + `args:` map format | **UNKNOWN** — introduced in later Calamares versions |
| `@@ROOT@@` substitution | Works ONLY inside YAML string values, NOT inside bash scripts |
| Script list items | Each item is a SEPARATE command, NOT command + args |
| Mount module | Silently fails without root privileges |
| `pkexec calamares` | Required to give Calamares root for mount/grub operations |
| `live-config` purged from squashfs | Correct for clean initramfs — BUT requires manual `useradd liveuser` at build time |

---

## BUILD HISTORY — BUILD 90 TO 119

---

### Builds 90–102 — ISO Produced, No Bootable Option After Install
**Date Range:** Mar 15 – Mar 25, 2026
**Build Result:** ✅ ISO produced, ❌ VirtualBox: "No bootable option or device was found"
**Root Cause (unknown at the time):** Multiple layered problems with Calamares config
**Fix Applied:** None — problem not yet diagnosed
**Outcome:** All ISOs booted to live environment, but after clicking Install + Done + reboot, system failed to boot from disk

---

### Builds 103–107 — Partitions Not Formatted
**Date Range:** Mar 26–28, 2026
**Build Result:** ✅ ISO produced
**Installer Symptom:** Installer ran but disk had wrong partition layout (only 1 partition instead of 2), swap partition appeared and broke formatting
**Root Cause:** `partition.conf` had conflicting swap configuration:
```yaml
# BROKEN (before fix):
userSwapChoices:
  - none
  - small
  - suspend
  - reuse
```
This caused Calamares to create a 3rd swap partition, then fail to format correctly
**Fix Applied (Build 107):** Restricted to `none` only, removed extra swap options:
```yaml
userSwapChoices:
  - none
```
**Outcome:** Partitions correctly created (sda1 = EFI, sda2 = ext4), but still no files installed on disk

---

### Build 108 — No Modules Executing At All
**Date Range:** Mar 30, 2026
**Build Result:** ✅ ISO produced
**Installer Symptom:** Installation appeared to "complete" instantly with no real work done
**Root Cause:** Custom shellprocess instances (`unpack`, `machineid`, `timezone`, `install-grub`) were listed in the exec sequence but NEVER declared in the `instances:` section of `settings.conf`. Calamares silently skipped them.
**Fix Applied:** Added full `instances:` block to `branding/calamares/settings.conf`:
```yaml
instances:
  - id: format-check
    module: shellprocess
    config: shellprocess-format-check.conf
  - id: unpack
    module: shellprocess
    config: shellprocess-unpack.conf
  - id: machineid
    module: shellprocess
    config: shellprocess-machineid.conf
  - id: timezone
    module: shellprocess
    config: shellprocess-timezone.conf
  - id: install-grub
    module: shellprocess
    config: shellprocess-install-grub.conf
```
**Outcome:** ❌ "Command /bin/bash failed to start" — new error

---

### Builds 109–110 — "bash failed to start" Error
**Date Range:** Mar 30–31, 2026
**Build Result:** ✅ ISO produced
**Installer Symptom:** Calamares showed "Command /bin/bash failed to start" immediately
**Root Cause:** A stray invalid `partition:` config block was present at the TOP of `settings.conf` (above the proper keys), breaking YAML parsing and causing Calamares to fail on initialization
**Fix Applied:** Removed the invalid `partition:` block entirely from `settings.conf`
**Outcome:** ❌ Same "bash failed to start" error

---

### Builds 111–112 — Still "bash failed to start"
**Date Range:** Mar 31 – Apr 1, 2026
**Build Result:** ✅ ISO produced
**Installer Symptom:** Same "bash failed to start"
**Root Cause Investigated:** Thought `---` YAML document separator was required in shellprocess configs
**Fix Applied (Build 112):** Added `---` to top of all shellprocess `.conf` files
**Outcome:** ❌ Still failed — wrong hypothesis

---

### Build 113 — Discovered `args:` Is Unsupported in Calamares 3.2.x
**Date Range:** Apr 1, 2026
**Build Result:** ✅ ISO produced
**Root Cause Found:** Calamares 3.2.x shellprocess module **completely ignores** the `args:` key. The original configs used:
```yaml
script:
  - /bin/bash
  - -c
  - args:
      - "some command"
```
This silently did nothing — `/bin/bash` was run with no arguments, causing "bash failed to start"
**Fix Applied:** Rewrote all shellprocess configs to call external `.sh` script files:
```yaml
script:
  - /usr/lib/solvionyx/installer/unpack.sh
```
**Outcome:** ✅ Scripts now execute — but ❌ `@@ROOT@@` substitution not working inside scripts

---

### Build 114 — `@@ROOT@@` Not Substituted Inside Script Bodies
**Date Range:** Apr 2, 2026
**Build Result:** ✅ ISO produced
**Installer Symptom:** "No space left on device" at 21% — extracting to literal directory named `@@ROOT@@`
**Root Cause:** Scripts used `TARGET="${1:-@@ROOT@@}"` as fallback — but `@@ROOT@@` inside bash scripts is NEVER substituted (substitution only happens in YAML string values). With no `$1` argument, it used the literal string `@@ROOT@@` as the target directory
**Fix Applied:** 
- Scripts changed to accept `$1` as the target mount point (no fallback)
- shellprocess configs pass `@@ROOT@@` as a second list item (which Calamares substitutes in YAML then passes as arg):
```yaml
script:
  - /usr/lib/solvionyx/installer/unpack.sh
  - "@@ROOT@@"
```
**Outcome:** ✅ `@@ROOT@@` substituted correctly — but ❌ "No space left" still: mount still failing

---

### Build 115 — Partitions Not Mounting (Confirmed with Diagnostics)
**Date Range:** Apr 2, 2026
**Build Result:** ✅ ISO produced
**Installer Symptom:** "No space left on device" — files extracting to tmpfs RAM (only ~4 GB)
**Root Cause Found:** Added diagnostics to `unpack.sh`. Output showed:
```
/dev/sda1 and /dev/sda2 exist but are NOT mounted
Extracting to /tmp/calamares-root-xxx which is on tmpfs (RAM)
```
The `mount` module was silently failing — partitions were formatted but never mounted
**Fix Applied:** Added diagnostic output to `unpack.sh` to confirm mount state
**Outcome:** ❌ Mount module still failing — needed to find root cause

---

### Build 116 — `shellprocess@format-check` Breaking UUID Tracking
**Date Range:** Apr 2, 2026
**Build Result:** ✅ ISO produced
**Root Cause Found:** `shellprocess@format-check` was listed AFTER `mount` in the exec sequence:
```yaml
exec:
  - partition      # creates partitions, stores UUIDs in global storage
  - mount          # reads UUIDs from global storage to mount partitions
  - shellprocess@format-check  # ← RE-FORMATS partitions! New UUIDs!
```
The `format-check` script was re-running `mkfs` on the partitions AFTER Calamares stored the original UUIDs. The mount module then tried to mount by the old (stale) UUIDs and failed silently.
**Fix Applied:** Removed `shellprocess@format-check` from the `exec` sequence entirely
**Outcome:** ❌ Mount still failing — found another root cause (privileges)

---

### Build 117 — Calamares Running Without Root Privileges
**Date Range:** Apr 3, 2026
**Build Result:** ✅ ISO produced
**Root Cause Found:** Calamares was launched by GNOME autostart as `liveuser` (non-root). The `mount()` syscall requires CAP_SYS_ADMIN. Even with polkit rules, the actual `mount()` call in Calamares C++ code fails without being root.
**Fix Applied:** Changed Calamares autostart launcher to use `pkexec`:
```bash
# BEFORE:
calamares

# AFTER:
pkexec calamares
```
**Outcome:** ✅ Mount NOW WORKS — partitions mounted — but ❌ GRUB not installed

---

### Build 118 — GRUB Not Installing (Script Gets No Argument)
**Date Range:** Apr 3–4, 2026
**Build Result:** ✅ ISO produced
**Installer Symptom:** 
```
Command /usr/lib/solvionyx/installer/unpack.sh finished with exit code 1.
ERROR: No target mount point passed as argument
```
**Root Cause:** The two-item list format:
```yaml
script:
  - /usr/lib/solvionyx/installer/unpack.sh   # ← runs as command 1
  - "@@ROOT@@"                                 # ← runs as command 2 (separate!)
```
Each list item is a SEPARATE command in Calamares. The path gets run as a command by itself (`/tmp/calamares-root-xxx` as a command = fails), and the script gets no `$1`.

**Confirmed Working (from mount check in VM):**
```
✅ /dev/sda2 on /tmp/calamares-root-h_heylwr type ext4
✅ /dev/sda1 on /tmp/calamares-root-h_heylwr/boot/efi type vfat
✅ Files visible at /mnt/bin, /mnt/etc, /mnt/usr (from a previous test)
❌ /boot/efi/EFI/BOOT/BOOTX64.EFI — MISSING
❌ /boot/grub/grub.cfg — MISSING
```
**Fix Applied (Build 119):** Moved entire script logic inline into YAML using `command:` + `args:` format with `@@ROOT@@` substituted inside the YAML content:
```yaml
script:
  - command: /bin/bash
    args:
      - -c
      - |
        set -e
        TARGET="@@ROOT@@"
        [full script inline here]
```
**Outcome:** ⏳ Build 119 delivered to Desktop — UNTESTED

---

### Build 122 — CURRENT BUILD (In Progress — grub-install --force-extra-removable)
**Date:** Apr 6, 2026
**Build Result:** ⏳ Building now
**Changes Applied:**
1. `install-grub.sh` — Replaced dual-attempt grub-install logic with single call using `--force-extra-removable`. This flag instructs grub-install to write `EFI/BOOT/BOOTX64.EFI` (the removable media fallback path that VirtualBox's EFI firmware scans). Added hard exit if `BOOTX64.EFI` is missing after install. Replaced `grub-mkconfig` with `update-grub`.
2. `settings.conf` — Removed `grubcfg` from exec sequence. It conflicted with `shellprocess@install-grub` by writing a `grub.cfg` via Calamares native logic before our script ran. Our script now owns `update-grub` entirely.

**Key GRUB flag:**
```bash
grub-install --target=x86_64-efi --efi-directory=/boot/efi \
  --bootloader-id=Solvionyx --force-extra-removable --recheck
```
`--force-extra-removable` = writes `EFI/BOOT/BOOTX64.EFI` in addition to `EFI/Solvionyx/grubx64.efi`

**Verification added:**
```bash
if [ ! -f "$1/boot/efi/EFI/BOOT/BOOTX64.EFI" ]; then
  echo "FATAL: GRUB fallback file not created!"; exit 1
fi
```

**Expected outcome:** VirtualBox EFI firmware finds `BOOTX64.EFI` at the standard removable media path → system boots from disk.

**Outcome:** ⏳ Awaiting test

---

### Build 119 — TESTED — FAILED (`command:` + `args:` unsupported in Calamares 3.2.x)
**Date:** Apr 4–5, 2026
**Build Result:** ✅ ISO produced (2.2 GB on Desktop as Build119.iso.xz)
**Fix Applied:** Inline bash script in shellprocess YAML using `command:` + `args:` format with `@@ROOT@@` substituted directly in the script content

**⚠️ RISK:** The `command:` + `args:` map format may NOT be supported in Calamares 3.2.x.

**Known behaviour for @@ROOT@@ passing in Calamares 3.2.x:**
- ❌ `args:` key ignored completely
- ❌ Two-item list `[script, "@@ROOT@@"]` — each item runs as a separate command
- ❌ `@@ROOT@@` inside bash script body — never substituted
- ✅ `@@ROOT@@` inline in a single YAML string value — IS substituted

**Next approach if Build 119 fails (Build 120):**
Auto-detect mount point from live mount table — no `@@ROOT@@` needed at all:
```yaml
script:
  - "bash -c 'TARGET=$(mount | grep calamares-root | grep ext4 | head -1 | awk \"{print \\$3}\") && /usr/lib/solvionyx/installer/unpack.sh \"$TARGET\"'"
```

---

## CURRENT CONFIG STATE (Build 119)

### `branding/calamares/settings.conf` — exec sequence
```yaml
exec:
  - partition
  - mount
  - shellprocess@unpack
  - shellprocess@machineid
  - shellprocess@timezone
  - fstab
  - create-user
  - keyboard
  - displaymanager
  - networkcfg
  - hwclock
  - services-systemd
  - grubcfg
  - shellprocess@install-grub
  - umount
```
> ✅ `shellprocess@format-check` removed (was breaking UUID tracking)

### `branding/calamares/modules/shellprocess-unpack.conf`
```yaml
---
dontChroot: true
timeout: 600
script:
  - command: /bin/bash
    args:
      - -c
      - |
        TARGET="@@ROOT@@"
        [full unpack logic inline]
```

### `branding/calamares/modules/shellprocess-install-grub.conf`
```yaml
---
dontChroot: true
timeout: 120
script:
  - command: /bin/bash
    args:
      - -c
      - |
        TARGET="@@ROOT@@"
        [full grub install logic inline]
```

### `partition.conf`
```yaml
efiSystemPartition: /boot/efi
initialPartitioningChoice: erase
userSwapChoices:
  - none
defaultFileSystemType: ext4
```

---

## WHAT'S CONFIRMED WORKING ✅

| Component | Status | Confirmed In |
|-----------|--------|--------------|
| Partition creation (sda1 EFI, sda2 ext4) | ✅ Working | Build 107+ |
| Calamares instances declared | ✅ Working | Build 108+ |
| Calamares runs with root (pkexec) | ✅ Working | Build 117+ |
| Mount module mounts partitions | ✅ Working | Build 117+ |
| Files extracted to disk (unpack) | ✅ Confirmed | Build 118 VM test |
| machineid.sh chroots into target | ✅ Fixed | Build 121 |
| timezone.sh chroots into target | ✅ Fixed | Build 121 |
| GRUB `--force-extra-removable` (BOOTX64.EFI) | ⏳ Build 122 | Awaiting test |
| System boots from disk | ❌ Not yet confirmed | — |

---

## WHAT'S NOT YET FIXED ❌

| Issue | Risk Level | Next Action |
|-------|-----------|-------------|
| BOOTX64.EFI written to EFI partition | 🔴 HIGH | Test Build 122 |
| System boots after clicking Done | 🔴 HIGH | Final test |

---

## NEXT TEST STEPS (Build 122)

## NEXT TEST STEPS (Build 122)

After running the installer, open a terminal in the live session **before clicking Done**:
```bash
# Confirm BOOTX64.EFI was created by --force-extra-removable
ls /tmp/calamares-root-*/boot/efi/EFI/BOOT/BOOTX64.EFI && echo "✅ GRUB fallback OK" || echo "❌ MISSING"

# Confirm named entry also exists
ls /tmp/calamares-root-*/boot/efi/EFI/Solvionyx/grubx64.efi && echo "✅ grubx64.efi OK" || echo "❌ MISSING"

# Confirm grub.cfg was generated
ls /tmp/calamares-root-*/boot/grub/grub.cfg && echo "✅ grub.cfg OK" || echo "❌ MISSING"

# If any check fails — read the log
sudo cat /root/.cache/calamares/session.log | tail -80
```

If all pass → click Done → shut down VM → **remove ISO** from VirtualBox storage → start VM → 🎉
```bash
# In VM terminal — check if GRUB was installed
ls /tmp/calamares-root-*/boot/efi/EFI/BOOT/BOOTX64.EFI && echo "✅ GRUB OK" || echo "❌ GRUB MISSING"
ls /tmp/calamares-root-*/boot/grub/grub.cfg && echo "✅ grub.cfg OK" || echo "❌ grub.cfg MISSING"

# Check what went wrong if it failed
cat ~/.cache/calamares/session.log | grep -A5 "ERROR\|Failed"
```

If GRUB is present → Click Done → Remove ISO → Reboot → 🎉 Done!
If GRUB is missing → Paste session.log output to diagnose Build 120
