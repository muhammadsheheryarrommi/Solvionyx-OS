# Building Solvionyx OS (Aurora)

## Prerequisites (Linux host, e.g. Ubuntu on WSL2)

```bash
sudo apt-get update
sudo apt-get install -y debootstrap squashfs-tools xorriso grub-efi-amd64-bin \
  grub-common shim-signed dosfstools sbsigntool
```

## Clean a failed or partial build (WSL / Linux)

Removes `~/solvionyx-build/solvionyx_build` and safely unmounts chroot bind mounts:

```bash
sudo bash build/clean_build_workspace.sh
```

**Fresh build** (clean + sync logos + GNOME; run as root in WSL):

```bash
sudo bash build/wsl_fresh_build.sh
```

## Client logos (Phase 2 Foundation)

Place or keep these files under `branding/logo/`:

| File | Purpose |
|------|---------|
| `Boot logo.png` | Plymouth boot splash |
| `OS default logo dark mode.png` | System mark (dark UI) |
| `OS default logo light mode.png` | Light-background surfaces |
| `Installer logo.png` | Calamares (Scroll Group 5 / Aurora wordmark) |

Sync into canonical paths before building:

```bash
bash branding/scripts/sync-client-logos.sh
```

## Build an edition

```bash
cd Solvionyx-OS
sudo bash build/builder_v6_ultra.sh gnome
# sudo bash build/builder_v6_ultra.sh kde
# sudo bash build/builder_v6_ultra.sh xfce
```

ISO output: `~/solvionyx-build/solvionyx_build/` (compressed `.xz` when enabled).

## Verify branding after build (VM)

1. **Plymouth** — boot shows Solvionyx logo on dark background  
2. **Calamares** — installer sidebar uses Aurora wordmark  
3. **GDM / SDDM / LightDM** — greeter shows `solvionyx.png`  
4. **About** — Settings → About shows Solvionyx OS + logo  
5. **Welcome / Control Center** — Aurora-styled PyQt apps with client logos  

## Note on “Debian” in technical paths

Solvionyx OS uses **Solvionyx** names and logos everywhere users see them (installer, login, About, MOTD, slideshow). Some **internal** paths and mirrors (for example `deb.debian.org` in `sources.list`, or `/etc/debian_version` as a compatibility file) remain so `apt` and third‑party tools keep working. They are not shown in the graphical desktop branding.

## Optional login sound

Add `branding/audio/boot/boot-chime.mp3` (or `solvionyx-boot-startup.mp3`) and rebuild.
