#!/bin/bash
# Solvionyx OS - GRUB Boot Diagnostic Script
# Run this in multiple scenarios:
#   1. From live ISO before installation
#   2. During installation (TTY2)
#   3. After installation, before reboot
#   4. From live ISO after boot failure

set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

echo -e "${BLUE}╔═══════════════════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║  Solvionyx OS - GRUB Boot Diagnostic Tool            ║${NC}"
echo -e "${BLUE}╚═══════════════════════════════════════════════════════╝${NC}"
echo ""

# ────────────────────────────────────────────────────────────────────────────
# Check 1: Boot Mode (UEFI vs BIOS)
# ────────────────────────────────────────────────────────────────────────────
echo -e "${BLUE}[1/7] Boot Mode Check${NC}"
if [ -d /sys/firmware/efi ]; then
    echo -e "${GREEN}✅ Running in UEFI mode${NC}"
    if [ -d /sys/firmware/efi/efivars ]; then
        EFI_VARS=$(ls -1 /sys/firmware/efi/efivars 2>/dev/null | wc -l)
        echo -e "   EFI variables available: $EFI_VARS"
    fi
else
    echo -e "${RED}❌ Running in Legacy BIOS mode${NC}"
    echo -e "${YELLOW}   ⚠ GRUB EFI installation will FAIL in BIOS mode${NC}"
    echo -e "${YELLOW}   ⚠ VirtualBox: Enable EFI in VM settings${NC}"
fi
echo ""

# ────────────────────────────────────────────────────────────────────────────
# Check 2: Find Target Mount Point
# ────────────────────────────────────────────────────────────────────────────
echo -e "${BLUE}[2/7] Target System Detection${NC}"

# Try multiple methods to find the target
TARGET=""
for candidate in \
    "/tmp/calamares-root-"* \
    "/tmp/target" \
    $(mount | grep -E "sda2|vda2|nvme0n1p2" | grep -v "boot" | awk '{print $3}' | head -1); do
    if [ -d "$candidate" ] && [ -d "$candidate/boot" ]; then
        TARGET="$candidate"
        break
    fi
done

if [ -n "$TARGET" ] && [ -d "$TARGET" ]; then
    echo -e "${GREEN}✅ Target found: $TARGET${NC}"
    ls -la "$TARGET" 2>/dev/null | head -5
else
    echo -e "${YELLOW}⚠ No installation target found (not installed yet?)${NC}"
    echo -e "   Current mounts:"
    mount | grep -E "sda|vda|nvme" | head -5 || true
fi
echo ""

# ────────────────────────────────────────────────────────────────────────────
# Check 3: Disk Partitions
# ────────────────────────────────────────────────────────────────────────────
echo -e "${BLUE}[3/7] Disk Partition Layout${NC}"
lsblk -f 2>/dev/null || lsblk 2>/dev/null || echo "lsblk not available"
echo ""

# ────────────────────────────────────────────────────────────────────────────
# Check 4: EFI Partition Mount
# ────────────────────────────────────────────────────────────────────────────
echo -e "${BLUE}[4/7] EFI System Partition${NC}"
EFI_MOUNTS=$(mount | grep -i "efi" || true)
if [ -n "$EFI_MOUNTS" ]; then
    echo -e "${GREEN}✅ EFI partition(s) mounted:${NC}"
    echo "$EFI_MOUNTS"
else
    echo -e "${RED}❌ No EFI partition mounted${NC}"
fi

if [ -n "$TARGET" ] && mountpoint -q "$TARGET/boot/efi" 2>/dev/null; then
    echo -e "${GREEN}✅ $TARGET/boot/efi is a mountpoint${NC}"
elif [ -n "$TARGET" ]; then
    echo -e "${RED}❌ $TARGET/boot/efi is NOT a mountpoint${NC}"
fi
echo ""

# ────────────────────────────────────────────────────────────────────────────
# Check 5: EFI Files on Target
# ────────────────────────────────────────────────────────────────────────────
echo -e "${BLUE}[5/7] EFI Bootloader Files${NC}"
if [ -n "$TARGET" ] && [ -d "$TARGET/boot/efi/EFI" ]; then
    echo -e "${GREEN}✅ EFI directory exists${NC}"
    echo "   Contents:"
    ls -lR "$TARGET/boot/efi/EFI" 2>/dev/null || ls -l "$TARGET/boot/efi/EFI" 2>/dev/null
    
    # Check specific files
    GRUB_EFI="$TARGET/boot/efi/EFI/Solvionyx/grubx64.efi"
    FALLBACK="$TARGET/boot/efi/EFI/BOOT/BOOTX64.EFI"
    
    echo ""
    if [ -f "$GRUB_EFI" ]; then
        echo -e "${GREEN}✅ Found: EFI/Solvionyx/grubx64.efi${NC} ($(stat -f%z "$GRUB_EFI" 2>/dev/null || stat -c%s "$GRUB_EFI" 2>/dev/null || echo "?" ) bytes)"
    else
        echo -e "${RED}❌ Missing: EFI/Solvionyx/grubx64.efi${NC}"
    fi
    
    if [ -f "$FALLBACK" ]; then
        echo -e "${GREEN}✅ Found: EFI/BOOT/BOOTX64.EFI${NC} (VirtualBox fallback) ($(stat -f%z "$FALLBACK" 2>/dev/null || stat -c%s "$FALLBACK" 2>/dev/null || echo "?") bytes)"
    else
        echo -e "${RED}❌ Missing: EFI/BOOT/BOOTX64.EFI${NC}"
        echo -e "${YELLOW}   ⚠ VirtualBox needs this file to boot${NC}"
    fi
else
    echo -e "${RED}❌ EFI directory not found${NC}"
    if [ -n "$TARGET" ]; then
        echo "   Checking $TARGET/boot:"
        ls -la "$TARGET/boot" 2>/dev/null | head -10 || true
    fi
fi
echo ""

# ────────────────────────────────────────────────────────────────────────────
# Check 6: GRUB Configuration
# ────────────────────────────────────────────────────────────────────────────
echo -e "${BLUE}[6/7] GRUB Configuration${NC}"
if [ -n "$TARGET" ] && [ -f "$TARGET/boot/grub/grub.cfg" ]; then
    echo -e "${GREEN}✅ Found: /boot/grub/grub.cfg${NC}"
    GRUB_SIZE=$(stat -f%z "$TARGET/boot/grub/grub.cfg" 2>/dev/null || stat -c%s "$TARGET/boot/grub/grub.cfg" 2>/dev/null || echo "0")
    echo "   Size: $GRUB_SIZE bytes"
    if [ "$GRUB_SIZE" -lt 100 ]; then
        echo -e "${YELLOW}   ⚠ Config file is very small (possibly empty?)${NC}"
    fi
    echo "   First 10 lines:"
    head -10 "$TARGET/boot/grub/grub.cfg" 2>/dev/null | sed 's/^/   /'
else
    echo -e "${RED}❌ Missing: /boot/grub/grub.cfg${NC}"
fi
echo ""

# ────────────────────────────────────────────────────────────────────────────
# Check 7: Calamares Logs
# ────────────────────────────────────────────────────────────────────────────
echo -e "${BLUE}[7/7] Installation Logs${NC}"
if [ -f /var/log/calamares/session.log ]; then
    echo -e "${GREEN}✅ Calamares log exists${NC}"
    
    echo ""
    echo "   Key install-grub messages:"
    grep -E "\[install-grub\]" /var/log/calamares/session.log | tail -20 | sed 's/^/   /' || echo "   (none found)"
    
    echo ""
    echo "   Errors/Warnings:"
    grep -iE "error|warning|fail" /var/log/calamares/session.log | grep -i grub | tail -10 | sed 's/^/   /' || echo "   (none found)"
    
    echo ""
    echo -e "   Full log saved. To view:"
    echo -e "   ${YELLOW}sudo less /var/log/calamares/session.log${NC}"
else
    echo -e "${YELLOW}⚠ Calamares log not found (not installed yet?)${NC}"
fi
echo ""

# ────────────────────────────────────────────────────────────────────────────
# Summary
# ────────────────────────────────────────────────────────────────────────────
echo -e "${BLUE}╔═══════════════════════════════════════════════════════╗${NC}"
echo -e "${BLUE}║  Diagnostic Summary                                   ║${NC}"
echo -e "${BLUE}╚═══════════════════════════════════════════════════════╝${NC}"

ISSUES=0

if [ ! -d /sys/firmware/efi ]; then
    echo -e "${RED}❌ NOT running in UEFI mode${NC}"
    ((ISSUES++))
fi

if [ -n "$TARGET" ]; then
    if [ ! -f "$TARGET/boot/efi/EFI/BOOT/BOOTX64.EFI" ]; then
        echo -e "${RED}❌ Fallback bootloader (BOOTX64.EFI) is missing${NC}"
        ((ISSUES++))
    fi
    
    if [ ! -f "$TARGET/boot/grub/grub.cfg" ]; then
        echo -e "${RED}❌ GRUB configuration is missing${NC}"
        ((ISSUES++))
    fi
fi

if [ $ISSUES -eq 0 ]; then
    echo -e "${GREEN}✅ No obvious issues detected${NC}"
    echo -e "   If boot still fails, check VirtualBox boot order and EFI settings"
else
    echo -e "${RED}Found $ISSUES critical issue(s)${NC}"
fi

echo ""
echo -e "Save this output and share with the diagnostic report."
echo -e "To save: ${YELLOW}./verify-grub-install.sh | tee ~/grub-diagnostic.txt${NC}"
echo ""
