# BUILD-STATE.md — Solvionyx OS ISO build, halted 2026-09-08

**Status: build STOPPED. Chroot must be DISCARDED and rebuilt. Nothing is mounted.**
**Update 2026-09-08: the builder bug that caused this is fixed (§3). The chroot
itself is still poisoned and must still be deleted before rebuilding.**

This file is written for someone with zero prior context. Read it top to bottom
before touching anything.

---

## 0. Where the build actually runs (read this first)

The ISO build does **not** run on the Mac and does **not** run on the `solviony`
production server (147.135.115.121). It runs inside a **local Lima VM**:

```
VM name:   solvionyx-build          (limactl list)
VM type:   vz, x86_64, 4 CPU, 8 GiB RAM, 80 GiB sparse disk
VM dir:    ~/.lima/solvionyx-build/
```

There is also a **UTM** VM on this Mac (`~/Library/Containers/com.utmapp.UTM/
Data/Documents/Linux.utm`). It is **not** the build VM — it is powered off, was
last modified 2026-07-05, and contains no build artifacts. Do not go looking for
the build there. The build VM is the Lima one above.

macOS has no `losetup`, no `debootstrap`, and no bind mounts, so any build
command must be run *inside* that VM. The repo is visible inside the VM at
`/Users/reese/Developer/Solvionyx-OS` — but **read-only** (`lima.yaml` has
`mounts: - location: "~"` with `writable: true` left commented out). That is why
all build output lives on the VM's own disk, not in the repo.

**Important gotcha:** `limactl shell solvionyx-build` hangs (it tries to resolve
the host cwd through the read-only home mount). Use direct SSH instead:

```bash
ssh -F ~/.lima/solvionyx-build/ssh.config lima-solvionyx-build
```

The build was run under `sudo`, so `$HOME` inside the build was `/root`, **not**
the `reese.guest` home. The real paths are therefore:

```
BUILD_DIR  = /root/solvionyx-build/solvionyx_build
CHROOT_DIR = /root/solvionyx-build/solvionyx_build/chroot
```

(`build/builder_v6_ultra.sh` lines 89–90 define these as `$HOME/...`, which is
why they resolve under `/root` when run with sudo. Looking for them under
`/home/reese.guest` will find nothing — that is expected, not a missing build.)

---

## 1. Builder stage reached

Builder: `build/builder_v6_ultra.sh` (~2740 lines). Timeline from file mtimes
inside the VM, all 2026-09-07:

| Time  | What completed |
|-------|----------------|
| 23:02 | chroot bootstrapped (Debian bookworm); `iso/`, `uki/`, `signed-iso/` skeletons created |
| 23:03–23:14 | package installation ran (builder's `===== INSTALLING PACKAGES =====` block, line ~391) |
| 23:12 | `linux-image-6.1.0-52-amd64` installed; `/vmlinuz` + `/initrd.img` symlinks repointed to `-52` |
| 23:16 | `/etc`, `/run` last written |
| 23:19 | `initrd.img-6.1.0-50-amd64` generated (82 MB); `iso/live/{vmlinuz,initrd.img}` staged |
| 23:41 | `filesystem.squashfs` built (2.4 GB, line ~2500); `efi.img` built (256 MB); `iso/EFI/BOOT/{BOOTX64.EFI,grubx64.efi,grub.cfg}` written |
| 00:10 | **VM hard-killed** (see §2) |

**Exact stop point: builder line ~2676**, i.e. after `$ESP_IMG` (`efi.img`) was
built but *before* `cp "$ESP_IMG" "$ISO_DIR/efi.img"` and before the
`xorriso -as mkisofs` call at line 2682.

Evidence: `iso/efi.img` does not exist, and no `.iso` file exists anywhere under
`$BUILD_DIR`.

**Never ran:** ISO assembly (xorriso, line 2682), Secure Boot signing
(line 2696+). `uki/` and `signed-iso/` are both **empty**.

---

## 2. Why it stopped

Not a build error — **host disk exhaustion on the Mac.**

From `~/.lima/solvionyx-build/ha.stderr.log`:

```
00:10:13  Received SIGTERM, shutting down the host agent
00:10:14  failed to emit an event ... write /dev/stdout: no space left on device
00:10:14  fatal: vz: CanRequestStop is not supported
```

The Mac's data volume filled up (it is still at **95% / 866 GiB used, 49 GiB
free**). The Lima host agent died, and because `vz` cannot request a graceful
guest stop, the VM was **killed abruptly** — the guest never shut down cleanly
and the builder's `trap ... EXIT` (`umount_chroot_fs`, line 129) never ran.

The likely trigger is the xorriso step: it would have written a ~2.7 GB ISO on
top of a 9.7 GB chroot plus a 2.4 GB squashfs, into an 80 GiB *sparse* VM disk
that must claim real host blocks as it grows.

**Free up host disk space before any rebuild.** The VM disk file alone is
currently 16.9 GiB allocated (`~/.lima/solvionyx-build/disk`).

---

## 3. Is the chroot resumable? — NO. Discard and rebuild.

The check requested was whether the dpkg diversions for `update-initramfs` and
`depmod` are still in place. **They are not — and that check is misleading here.
Do not rely on it.** Verified with `chroot "$CHROOT_DIR" dpkg-divert --list`:

```
diversion of /usr/share/man/man8/update-initramfs.8.gz to ...orig.initramfs-tools.8.gz by live-tools
diversion of /usr/share/dict/words to ...pre-dictionaries-common by dictionaries-common
diversion of /usr/share/man/man1/sh.1.gz to /usr/share/man/man1/sh.distrib.1.gz by dash
diversion of /usr/bin/firefox to /usr/bin/firefox.real by firefox-esr
diversion of /bin/sh to /bin/sh.distrib by dash
```

All five are **normal, package-owned, permanent** diversions. The only
`update-initramfs` entry is a *man page* diversion owned by `live-tools`. There
is **no `depmod` diversion at all**, and no diversion of either *binary*.

By the "diversions still in place = mid-stage" rule, this chroot would look
clean and resumable. **It is not.** The builder disables those two tools with a
diversion *plus a `/bin/true` symlink* (lines 383–386), and restores them at
lines 483–487. Here the diversion half was removed but the symlink half was not:

```
/usr/sbin/update-initramfs -> /bin/true      <-- STILL STUBBED (dated 23:05)
/sbin/depmod               -> /bin/kmod      <-- correctly restored
/usr/sbin/update-initramfs.disabled          <-- MISSING: the real binary is GONE
```

`dpkg -S /usr/sbin/update-initramfs` still reports `live-tools, initramfs-tools`
as owners, so dpkg believes a real script is there. It is not.

### Three fatal consequences

1. **The shipping kernel has no initramfs.** Both `linux-image-6.1.0-50-amd64`
   and `-52-amd64` are installed and `linux-image-amd64` points at `-52`, but
   only `initrd.img-6.1.0-50-amd64` exists. The `-52` initrd was never built
   because `update-initramfs` was `/bin/true` at that moment.
2. **`/initrd.img` is a dangling symlink** → `boot/initrd.img-6.1.0-52-amd64`,
   which does not exist. Confirmed: the path does not resolve.
3. ~~**No `modules.dep` for either kernel.**~~ **RETRACTED 2026-09-08 — not
   reliably established, and probably false.** It rested on
   `ls $CHROOT_DIR/lib/modules/*/modules.dep`, where `*` is expanded by the
   *unprivileged* shell. That shell cannot traverse `/root` (mode 700), so the
   glob never matched and `ls` reported "No such file" regardless of what was on
   disk. With the glob expanded as root (`sudo sh -c "ls .../*/modules.dep"`) the
   files list correctly. The original chroot has been deleted so this cannot be
   re-tested; but an `-50` initramfs *was* generated at 23:19 and
   `update-initramfs` needs `modules.dep` to do that, so it almost certainly
   existed. **Points 1 and 2 are the established defects.**

   Retained as a caution: `depmod` being stubbed during package installs is a
   genuine risk to `modules.dep`, which is why the builder now runs `depmod -a`
   per kernel and gates on the result.

The staged ISO payload is internally consistent but ships the *older* kernel:
`iso/live/vmlinuz` and `iso/live/initrd.img` are both byte-identical to the
`-50` pair (md5 verified). Even so, consequence 3 alone makes it unbootable.

### Verdict

Discard `$CHROOT_DIR` and rebuild from scratch. It is *theoretically* repairable
(`apt-get install --reinstall initramfs-tools` inside the chroot, then
`depmod -a` and `update-initramfs -c -k` for each kernel), but the chroot was
also hard-killed mid-write by a disk-full event, so an unknown number of other
package postinst steps may have silently no-opped the same way. A repaired
chroot would not be trustworthy as a release artifact.

### Builder bug to fix before rebuilding (this will recur otherwise)

`build/builder_v6_ultra.sh` has an asymmetry between disable and restore:

- Line 383–386 disable: `dpkg-divert --add --rename` **and** `ln -sf /bin/true`.
- Line 475 does a bare `dpkg-divert --remove` (no `--rename`), which drops the
  diversion record while leaving the real binary parked at `*.disabled`.
- Lines 307–308 and 396–397 then `rm -f /usr/sbin/update-initramfs.disabled`,
  which **deletes the real binary outright**.
- Line 483–484's `rm -f` + `--remove --rename` therefore has nothing to restore.

**✅ FIXED 2026-09-08** — the restore path is now symmetric and self-healing
(`restore_kernel_tool()`), `depmod -a` runs for every kernel before any
initramfs is generated, and the build now hard-fails if either tool is still
stubbed or if any kernel ends up without `modules.dep` / an initramfs. See the
"Milestone 7" section of CLAUDE.md. This does **not** repair the existing
chroot — it must still be deleted (step 3 below).

---

## 4. Repo state

- Branch `main`, HEAD `07e7b39` — *"M7 Issue 3: fix missing debian-archive-keyring install (mmdebstrap failure)"*.
- **Working tree was clean.** No file was edited-but-uncommitted when the build
  was halted. The only new file is this one, `BUILD-STATE.md`.
- Was **18 commits ahead of `origin/main`** and unpushed at halt time; those
  commits plus this file are being pushed now.
- No secrets or logs are tracked: `git ls-files` matches only
  `secureboot/.gitkeep`. `.gitignore` covers `secureboot/*`, `db.key*`,
  `db.crt*`, `*.env`, and `build*.log` / `build-output*.log`. The
  `.githooks/pre-commit` hook (`core.hooksPath=.githooks`) blocks staging them.

### Milestone status (from CLAUDE.md, unchanged by this session)

| # | Milestone | State |
|---|-----------|-------|
| 1 | Aurora UI reskin | Built (STEP 1 signed off; STEP 2 c–g built 2026-09-07) |
| 2 | Solviony ID + Cloud | Built 2026-09-07 |
| 3 | Solvy AI upgrade | All 4 tasks built 2026-09-07 |
| 4 | App Store + Labs | All 4 tasks built 2026-09-07 |
| 5 | Update framework | Built 2026-09-07 |
| 6 | Gaming Edition | Built 2026-09-07 (gated behind `GAMING=1`) |
| 7 | Build/ISO issues | **IN PROGRESS — this is the active work** |

Milestone 7 open items: Issue 3 (mmdebstrap/keyring) was fixed in HEAD and did
*not* recur — the bootstrap succeeded this run. Issue 4 (OOBE autostart /
first-boot-loop execution flow) is **still untouched — this is the main
remaining M7 work.** The `update-initramfs` restore bug in §3 was a new M7
issue found during this teardown; it is now fixed and tracked in CLAUDE.md as
Issue 5.

Also still outstanding (Hard Rule 1): the Secure Boot db key/cert must be
freshly generated and injected from CI secrets. `secureboot/` holds only
`.gitkeep`, so the signing stage would have been skipped anyway.

---

## 5. Teardown performed (2026-09-08 ~00:40)

Nothing needed force-unmounting. The bind mounts (`/dev`, `/dev/pts`, `/proc`,
`/sys` under `$CHROOT_DIR`) existed only inside the guest kernel and ceased to
exist when the VM was killed at 00:10.

The UTM VM was also checked and was powered off throughout (no UTM/QEMU
process running), so it held no mounts either.

Verified **on the Mac**: `mount | grep -c -i chroot` = **0**,
`mount | grep -c -i solvionyx` = **0**, `hdiutil info` lists **no attached
images** (the macOS equivalent of loop devices).

(Caution: some `ls .../*/...` checks in this document expanded their glob as
the unprivileged user and so could see nothing under `/root`. Findings that
depended on one are marked. Findings from explicit paths, `sudo chroot`, or
`sudo test` are unaffected.)

Verified **inside the VM** (booted read-only for inspection, then stopped):
`mount | grep -c /root/solvionyx-build` = **0**, `losetup -a` = **0 entries**.

No `umount -l` was required anywhere, because there was nothing left mounted.

---

## 6. THE EXACT NEXT STEP

Do **not** try to resume the halted build. In order:

1. **Free host disk space on the Mac.** It is at 95% (49 GiB free). This is what
   killed the build. Target well over ~30 GiB free before rebuilding.

2. ~~Fix the builder restore bug~~ — **done 2026-09-08**, see §3. No action
   needed; the fix is committed. The build will now abort with a `FATAL` line
   rather than silently producing an unbootable chroot.

3. **Delete the poisoned chroot and its outputs:**
   ```bash
   ssh -F ~/.lima/solvionyx-build/ssh.config lima-solvionyx-build \
     'sudo rm -rf /root/solvionyx-build/solvionyx_build'
   ```

4. **Start the VM and rebuild from scratch:**
   ```bash
   limactl start solvionyx-build
   ssh -F ~/.lima/solvionyx-build/ssh.config lima-solvionyx-build
   # then, inside the VM:
   sudo bash /Users/reese/Developer/Solvionyx-OS/build/builder_v6_ultra.sh 2>&1 \
     | tee /root/build-$(date +%s).log
   ```
   Note: the repo is mounted read-only inside the VM, so the log must go to a
   VM-local path (`/root/...`), not into the repo. That is also why no log from
   the halted run exists — its output went only to the terminal.

5. **Before trusting any future ISO**, verify inside the chroot:
   ```bash
   test ! -L "$CHROOT_DIR/usr/sbin/update-initramfs"   # must NOT be a symlink
   ls "$CHROOT_DIR"/lib/modules/*/modules.dep          # must exist for every kernel
   readlink -e "$CHROOT_DIR/initrd.img"                # must resolve
   ```

**The VM is currently STOPPED and the Mac is safe to reboot.**
