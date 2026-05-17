# Solvionyx OS GRUB Boot Failure - Diagnostic Guide

This guide will help us identify the root cause of the "No bootable option" error.

---

## Phase 1: Verify VirtualBox UEFI Settings

**CRITICAL**: VirtualBox must be configured for UEFI boot, not legacy BIOS.

### Steps:
1. In VirtualBox, select your VM
2. Click **Settings** → **System** → **Motherboard**
3. Verify these settings:
   - ✅ **Enable EFI (special OSes only)** - MUST be checked
   - Chipset: ICH9 or later
   - Boot Order: Optical first, then Hard Disk
   
4. Take a screenshot of this settings page

### Expected Result:
- If "Enable EFI" is NOT checked → **This is the problem**. The system boots in legacy BIOS mode.
- VirtualBox will ONLY boot from UEFI if this is enabled BEFORE creating the VM or installing the OS.

---

## Phase 2: Check Boot Mode During Installation

When the Solvionyx ISO boots, we need to verify it's running in UEFI mode.

### Steps (BEFORE running the installer):
1. Boot the live ISO
2. Open Terminal (Ctrl+Alt+T)
3. Run this command:
   ```bash
   [ -d /sys/firmware/efi ] && echo "✅ UEFI Mode" || echo "❌ Legacy BIOS Mode"
   ```

4. Also check:
   ```bash
   ls -la /sys/firmware/efi/efivars/ 2>/dev/null | head -10
   ```

### Expected Result:
- **UEFI Mode**: Directory exists, shows EFI variables
- **Legacy BIOS Mode**: Directory doesn't exist → **Installation will fail**

---

## Phase 3: Monitor Calamares Installation Logs (LIVE)

During installation, we need to see what the bootloader installer is actually doing.

### Steps:
1. Start the Solvionyx installer from the live desktop
2. **Immediately** press `Ctrl+Alt+F2` to switch to TTY2 (text console)
3. Login:
   - Username: `liveuser`
   - Password: (press Enter, no password)
4. Run this command to watch logs in real-time:
   ```bash
   sudo tail -f /var/log/calamares/session.log | grep -E "install-grub|ERROR|WARNING|mount|efi"
   ```
5. Press `Ctrl+Alt+F1` to return to the graphical installer
6. Complete the installation
7. Press `Ctrl+Alt+F2` again to see the log output

### What to Look For:
```
[install-grub] ✓ Running in UEFI mode
[install-grub] ✓ /boot/efi is mounted
[install-grub] ✓ grub-install with NVRAM succeeded  (or "trying --no-nvram")
[install-grub] ✓ Copied fallback: /boot/efi/EFI/BOOT/BOOTX64.EFI
[install-grub] ✓ Fallback bootloader confirmed
[install-grub] ✓ grub-mkconfig succeeded
```

### Trouble Signs:
```
❌ [install-grub] ERROR: Not running in UEFI mode
❌ [install-grub] WARNING: /boot/efi is NOT a mountpoint
❌ [install-grub] WARNING: grubx64.efi not found
❌ [install-grub] ERROR: Fallback bootloader missing
```

---

## Phase 4: Inspect Installed System (After Installation, Before Reboot)

After installation completes but **BEFORE clicking "Done"** or rebooting:

### Steps:
1. Keep Calamares open (don't click Done yet)
2. Open a new Terminal (Ctrl+Alt+T)
3. Run this diagnostic script:
   ```bash
   # Find where Calamares mounted the target
   TARGET=$(mount | grep -E "sda2|vda2" | grep -v boot | awk '{print $3}' | head -1)
   echo "Target: $TARGET"
   
   # Check EFI partition mount
   echo -e "\n=== EFI Partition ==="
   mount | grep efi
   
   # List EFI directory contents
   echo -e "\n=== EFI Files ==="
   sudo ls -lR $TARGET/boot/efi/EFI/
   
   # Check for GRUB files
   echo -e "\n=== GRUB Bootloader Check ==="
   [ -f "$TARGET/boot/efi/EFI/Solvionyx/grubx64.efi" ] && echo "✅ grubx64.efi found" || echo "❌ grubx64.efi MISSING"
   [ -f "$TARGET/boot/efi/EFI/BOOT/BOOTX64.EFI" ] && echo "✅ BOOTX64.EFI (fallback) found" || echo "❌ BOOTX64.EFI MISSING"
   
   # Check GRUB config
   echo -e "\n=== GRUB Config ==="
   [ -f "$TARGET/boot/grub/grub.cfg" ] && echo "✅ grub.cfg exists" || echo "❌ grub.cfg MISSING"
   
   # Save full logs
   echo -e "\n=== Saving Logs ==="
   sudo cp /var/log/calamares/session.log ~/calamares-install.log
   echo "✅ Logs saved to ~/calamares-install.log"
   ```

4. Take screenshots of the output
5. Save the log file:
   ```bash
   sudo cp /var/log/calamares/session.log ~/Desktop/calamares-install.log
   ```

---

## Phase 5: Inspect the Virtual Disk (If Boot Still Fails)

If the system still won't boot after installation, we need to see what's actually on the disk.

### Steps:
1. Boot the Solvionyx ISO again (as live session)
2. Open Terminal
3. Run:
   ```bash
   # List all partitions
   lsblk -f
   
   # Mount the EFI partition manually
   sudo mkdir -p /mnt/efi
   sudo mount /dev/sda1 /mnt/efi  # or vda1 if using virtio
   
   # Check what's on the EFI partition
   echo "=== EFI Partition Contents ==="
   ls -lR /mnt/efi/EFI/
   
   # Check if bootloader exists
   [ -f /mnt/efi/EFI/BOOT/BOOTX64.EFI ] && file /mnt/efi/EFI/BOOT/BOOTX64.EFI || echo "BOOTX64.EFI not found"
   
   # Mount the root partition
   sudo mkdir -p /mnt/root
   sudo mount /dev/sda2 /mnt/root  # or vda2
   
   # Check GRUB config on root
   [ -f /mnt/root/boot/grub/grub.cfg ] && head -30 /mnt/root/boot/grub/grub.cfg || echo "grub.cfg not found"
   ```

4. Share the output

---

## Phase 6: VirtualBox Boot Device Order

VirtualBox EFI looks for boot files in this order:
1. NVRAM entries (if set) - **Not available during install**
2. `/EFI/BOOT/BOOTX64.EFI` - **Fallback path** (what we rely on)
3. Removable media (CD/DVD)

### To check VirtualBox EFI shell:
1. Boot the VM
2. When you see "No bootable option" press **ESC** immediately
3. You should see the EFI boot menu
4. Select **Boot Manager** or **File Explorer**
5. Navigate through: `EFI` → `BOOT` → Check if `BOOTX64.EFI` exists

---

## Quick Diagnostic Checklist

Run through this before we make any code changes:

- [ ] VirtualBox: **Enable EFI** checkbox is ON
- [ ] Live ISO boots in UEFI mode (`/sys/firmware/efi` exists)
- [ ] During install: `/boot/efi` is mounted
- [ ] After install: `/boot/efi/EFI/BOOT/BOOTX64.EFI` exists
- [ ] After install: `/boot/grub/grub.cfg` exists
- [ ] Calamares logs show no errors for `[install-grub]`

---

## Expected Outputs for Working System

### `lsblk -f` (after install):
```
NAME   FSTYPE LABEL           UUID                                 MOUNTPOINT
sda                                                                 
├─sda1 vfat   EFI             xxxx-xxxx                            /boot/efi
└─sda2 ext4   Solvionyx-Root  xxxx-xxxx-xxxx-xxxx                  /
```

### `ls -R /boot/efi/EFI`:
```
/boot/efi/EFI:
BOOT/
Solvionyx/

/boot/efi/EFI/BOOT:
BOOTX64.EFI

/boot/efi/EFI/Solvionyx:
grubx64.efi
grub.cfg
```

---

## Share These Results

After running the diagnostics, please share:

1. **Screenshot**: VirtualBox System > Motherboard settings (showing EFI checkbox)
2. **Terminal output**: `[ -d /sys/firmware/efi ] && echo "UEFI" || echo "BIOS"`
3. **Screenshot or text**: Calamares log with `[install-grub]` messages
4. **Terminal output**: Contents of `/boot/efi/EFI/` after installation
5. **Screenshot**: VirtualBox EFI Boot Manager (if accessible via ESC at boot)

This will tell us exactly where the failure is happening.
