# CLAUDE.md — Solvionyx OS

Context for Claude Code sessions in this repository. Read before touching anything.

This file was regenerated fresh on 2026-09-06 against `Moonbridgesystems/Solvionyx-OS`
(HEAD `d4b2617`, "Phase 2+3: Installer user creation, AI assistant, full branding"). A
prior draft of this file existed and made several claims that direct verification
against this repo's actual current state disproved — see "Where the prior analysis was
wrong" below. Trust this version; if it and the prior draft disagree, this one was
checked against real file contents, git history, and the actual builder script.

---

## What this is

Solvionyx OS is a Debian 12 (Bookworm) derivative built by Solviony Inc. It ships in
three editions (GNOME / KDE / XFCE) and is assembled by a single large bash script that
debootstraps a chroot, installs packages, injects branding, and produces a live ISO with
a Calamares installer.

There is no application framework here. This repo is **a build script plus a pile of
assets and small Python/GTK/Qt utilities that get copied into a chroot.** Almost every
bug in it is a copy/path/permission bug, not a logic bug. Keep that in mind before
reaching for a clever fix.

**Entry point:** `build/builder_v6_ultra.sh` (~2400 lines). Everything flows through it.

```bash
sudo bash build/builder_v6_ultra.sh gnome   # or kde | xfce
# output -> solvionyx_build/
```

---

## Hard rules

1. **Never commit signing material.** No `db.key`, `db.crt`, `*.pem`, `*.p12`, no base64
   of any of them. `db.crt.b64`, `db.key.b64`, `secureboot/db.crt`, and `secureboot/db.key`
   were all tracked in git until Prompt A, Commit 2 (`git rm --cached`, `.gitignore`
   updated, a pre-commit hook now blocks re-adding anything matching these patterns) — a
   real 4096-bit RSA Secure Boot signing key + matching self-signed cert
   (`CN=Solvionyx SecureBoot`, valid 2025-12-07 to 2035-12-05), verified by decoding and
   cross-checking the public key fingerprint of both forms. **Untracking is not rotation
   — this key is still burned and still needs to be regenerated.** It also still exists
   in this branch's git history (a prior draft of this file claimed it "has been
   rotated" — that claim was false when checked, and removing it from the current tree
   doesn't retroactively make it true). Treat this key as compromised: generate a new
   one, and re-enroll it wherever the old one is trusted. CI should inject the new key from a
   secret at build time; the repo should never hold it.
2. **Never commit build logs.** `build*.log`, `build-output*.log`, `phase1-build.log`.
   Eighteen numbered `build-output-buildNN.log` files plus three more are currently
   tracked (~166k lines total) — clean these up.
3. **Never commit API keys or OAuth client secrets.** `solviony-ai/ai.env` is gitignored
   and must stay that way (confirmed: never committed). The Solviony platform
   integration guide (`docs/integration-guide.md`) originally included a real OAuth
   `client_secret` — it has been stripped from the copy in this repo. **Solvionyx OS
   must use the public device-flow client (client_id only, no secret)** — a distributed
   OS image is identical on every install, so any embedded secret is trivially
   extractable and provides no real security. If any code path requires a
   `client_secret`, that's a sign the OAuth server needs to register this client as
   public, not a sign the secret belongs in this codebase.
4. **All new shell scripts must be LF, not CRLF.** See the CRLF section below — this is
   a much bigger problem than "a handful of files."
5. **Do not modify Solviony backend services from this repo.** Solviony ID, Cloud, and
   Labs backends are out of scope for OS work. This repo consumes their APIs only.

---

## Platform constraints (do not fight these)

- **Debian 12 ships GNOME 43.** Core apps are libadwaita. libadwaita compiles its
  stylesheet in and ignores custom GTK themes. `gnome-control-center` **cannot** be
  reskinned. Any task that requires a redesigned Settings app requires writing a new
  GTK3 application, not theming.
- **Per-window blur/translucency is not available.** `Blur My Shell` covers shell
  surfaces only, not application windows.
- **Base is Bookworm.** Package versions are frozen. Anything needing a newer GNOME,
  Mesa, or kernel needs backports, explicitly configured.
- **No i386 architecture enabled.** Steam requires it (`dpkg --add-architecture i386`).
  Confirmed absent from `build/builder_v6_ultra.sh`.

---

## Repo layout

```
build/builder_v6_ultra.sh    THE build script. Start here for anything ISO-related.
build/env.sh                 Build variables.
build/config/package-lists/  Per-edition package lists (base/gnome/kde/xfce.list).
.github/workflows/           CI: builds all editions, signs, uploads to GCS, releases.

branding/                    Assets copied into the chroot.
  plymouth/                  Boot splash theme + script
  grub/Solvionyx-Aurora/     GRUB theme
  calamares/                 Installer branding, slideshow, custom Python module (create-user)
  gnome/*.gschema.override   GNOME defaults (wallpaper, UX)
  desktop-capabilities/      Per-DE command mappings read by welcome app

solviony-ai/                 Solvy assistant + the new Phase 2/3 "Solvionyx AI" pieces
                              (ai_launcher.py, ai_service.py, solvy-tray.py, solvy-cli.py,
                              solvy-quick.py) that install to /opt/solvionyx-ai/.
                              solviony-ai/solvy/ is the OLD PyQt5 implementation, now
                              installed to /usr/share/solvionyx/solvy/ (Prompt A, Commit 3).
                              solvy/runtime/ and solvy/onboarding/ are still uninstalled --
                              deliberately left for Milestone 3 to decide, not dead code.
welcome-app/                 First-boot Qt welcome app, install path now canonical.
                              solvionyx-welcome.py IS what autostarts; solvionyx-firstboot.sh
                              is still bypassed by the builder's own inline autostart entry
                              -- that's an execution-flow question for Milestone 7 Issue 4,
                              not a path problem (which Prompt A did fix).
control-center/              Solvionyx Control Center (GTK). Path was already canonical.
oem/                          Only solvionyx-oem-enable.sh remains -- a small dev/test
                              helper (manually flips the OEM flag file), not chroot-shipped
                              code. The orphaned cleanup .sh/.service here and under
                              branding/oem/ were deleted in Prompt A, Commit 4; the
                              builder's own inline implementation is what actually ships.
secureboot/                  Only .gitkeep is tracked now (Prompt A, Commit 2). The actual
                              key/cert are gitignored and must come from CI secrets --
                              they still need to be freshly generated; see Hard Rule 1.
docs/                        Scope PDF + sanitized integration guide (this session's additions)
design/reference/            Concept stills + video frames for the UI reskin (Milestone 1)
```

---

## Fixed by Prompt A (Foundation), 2026-09-07

Four commits, each reviewed as a diff before committing, per the brief:

1. **Line endings** — `.gitattributes` added (LF enforced for `.sh`/`.service`/`.desktop`/
   `.py`/`.conf`/`.script`); all 122 then-CRLF tracked files normalized to LF.
2. **Gitignore + cleanup** — `secureboot/*` (except `.gitkeep`), `db.key*`/`db.crt*`/
   `db.cer`, `*.pem`/`*.p12`/`*.pfx`/`*.env`, and every build-log variant are now
   gitignored. The actual tracked key/cert/log/`.bak.*` files were removed from tracking
   (`git rm --cached`, working tree untouched). A `.githooks/pre-commit` hook (enabled via
   `git config core.hooksPath .githooks`) now blocks staging anything matching those
   patterns, and separately blocks any staged diff introducing a PEM private-key header.
3. **Canonical paths** — welcome-app, solvy, and control-center all now agree on
   `/usr/share/solvionyx/<name>/`. The builder was the thing out of sync for welcome-app
   (installing to `/usr/share/solvionyx-welcome/` while every reference already assumed
   the canonical path); solvy had no install block at all before this.
4. **Dead code** — deleted: `tools/solvy/` entirely (confirmed byte-identical duplicate of
   `solviony-ai/solvy/` via md5sum, plus two files with zero references anywhere outside
   itself), `branding/auto-theme/{auto-theme.sh,auto-theme.service}` and
   `recovery/tools/recovery_menu.sh` (both literal one-line placeholder stubs -- "Auto
   theme placeholder running...", "Recovery Menu (Placeholder)" -- not real
   functionality), and both orphaned OEM-cleanup `.sh`/`.service` pairs under
   `branding/oem/` and `oem/` (the builder's own inline `solvionyx-oobe-cleanup.service`
   is the actual, working implementation). **Deliberately NOT deleted**:
   `solviony-ai/solvy/runtime/solvy-env.sh` and `solviony-ai/solvy/onboarding/` are a
   real, coherent, matched writer/reader pair (onboarding writes API keys to
   `/etc/solvionyx/ai/keys/*.key`, solvy-env.sh reads them) for the OLD Solvy's key
   storage -- genuinely unfinished, not dead, and Milestone 3 Task 1 ("unify API key
   storage on ONE path") is exactly where the decision to adapt or discard this belongs,
   not Prompt A.

**Still not done, not in scope for Prompt A:** the actual Secure Boot key needs to be
freshly generated (Hard Rule 1) and injected via CI secrets -- untracking it doesn't
rotate it. The autostart/first-boot-loop execution logic (Milestone 7, Issue 4) is
unchanged. None of Milestones 1-6 have started.

---

## Known defects (freshly verified 2026-09-06, resolved items marked; not carried over from any prior draft)

### CRLF line endings — repo-wide, not isolated — ✅ FIXED, Prompt A Commit 1

A prior draft of this file listed 7 specific CRLF-broken files. **The actual scope was
far larger.** Verified with `file` (not grep) on every tracked non-binary file: over 120
tracked files had CRLF or mixed CRLF/LF line endings, including `README.md`, `LICENSE`,
`.gitignore` itself, nearly everything under `branding/`, and most of `solviony-ai/solvy/`
(confirmed by raw byte inspection, `0d 0a` sequences, not just tool output). All
normalized to LF; `.gitattributes` now enforces LF going forward for the extensions that
actually break on CRLF (`.sh`/`.service`/`.desktop`/`.py`/`.conf`/`.script`).
`build/builder_v6_ultra.sh`'s `copy_unix_file()` (~line 907) still strips CR on copy as
defence in depth, but is no longer the only thing standing between a CRLF file and a
broken shebang.

### Install paths that didn't match what references expected — ✅ FIXED, Prompt A Commit 3

| What | Was installed to | Referenced as | Now |
|---|---|---|---|
| Welcome app | `/usr/share/solvionyx-welcome/` | `/usr/share/solvionyx/welcome-app/...` | Builder now installs to the canonical path the references already assumed |
| `solvy.desktop` (old PyQt5 Solvy) | nowhere | `/usr/share/solvionyx/solvy/solvy.py` | Builder now has a real install block for solvy's core files |
| Control-center | `/usr/share/solvionyx/control-center/` | same | Was already consistent |

`solvy-onboarding.desktop`/`.py` (`/usr/share/solvy/onboarding/...`) and the
`/usr/bin/solvy` vs `/usr/local/bin/solvy` mismatch were both in the dead
`tools/solvy/build/` duplicate tree — resolved by deleting that tree (Commit 4), not by
a path fix.

**Not fixed, and deliberately not touched:** the builder's inline autostart entry
(~line 1046, now shifted slightly by the solvy install block) execs `solvionyx-welcome.py`
directly and never touches `solvionyx-firstboot.sh`, regardless of where either file
lives — that's the real mechanical cause of the first-boot loop, and it's an execution-
flow question for Milestone 7 Issue 4 ("report the sequence in prose before changing
code"), not something Prompt A's path-consistency commit should silently alter.

The Phase 2/3 AI pieces (`ai_launcher.py`, `ai_service.py`, `solvy-tray.py`,
`solvy-quick.py`) install to `/opt/solvionyx-ai/` and were already internally consistent
— left untouched.

### Two orphaned OEM-cleanup implementations — ✅ DELETED, Prompt A Commit 4

`branding/oem/solvionyx-oem-cleanup.service` and `oem/solvionyx-oem-cleanup.service` were
two **different, both-unused** service files, each pointing at a `.sh` script under
`/usr/lib/solvionyx/oem*/` that the builder never created. The builder writes its own
third implementation entirely inline (heredoc, ~line 1504): `solvionyx-oobe-cleanup.service`
→ `/usr/libexec/solvionyx-oobe/cleanup`, which **is** correctly created and enabled and
is the one actually shipping. Both orphaned pairs deleted rather than rewired, since
re-wiring them would just create a third parallel, redundant implementation.

### Scripts never installed by the builder — mixed outcome, Prompt A Commit 4

Confirmed by direct grep against `build/builder_v6_ultra.sh`, none referenced anywhere:
- `recovery/tools/recovery_menu.sh` and `branding/auto-theme/{auto-theme.sh,.service}` —
  **deleted.** Both were literal one-line placeholder stubs (`echo "...Placeholder"` /
  `echo "Auto theme placeholder running..."`), not real, unfinished, or salvageable
  functionality.
- `solviony-ai/solvy/runtime/solvy-env.sh` (exports `OPENAI_API_KEY`/`GEMINI_API_KEY` by
  reading `/etc/solvionyx/ai/keys/*.key`) and `solviony-ai/solvy/onboarding/` (a real,
  95-line working GTK wizard that writes those same key files) — **left alone,
  deliberately not installed.** This is a genuine, coherent, matched pair for the OLD
  Solvy's key storage, not dead code in the "abandoned stub" sense. The new
  `ai_service.py` already reads keys from a different path (`/etc/solvionyx/ai.env`)
  instead, and Milestone 3 Task 1 explicitly calls for unifying onto ONE key-storage
  path — that milestone owns the decision of whether to adapt this onboarding UI onto
  the new path or build a fresh one, not Prompt A.
- `oem/solvionyx-oem-enable.sh` (8 lines, manually writes the `/etc/solvionyx/oem-enabled`
  flag the builder's own inline `enable-oem-mode` checks for) — **left alone.** Reads as
  a developer/testing helper for manually flipping the OEM flag, not something the image
  itself needs to ship.

### Solvy existed twice, confirmed byte-identical where they overlapped — ✅ DELETED, Prompt A Commit 4

`md5sum` confirmed `solviony-ai/solvy/solvy.py` and
`tools/solvy/build/usr/lib/solvy/solvy.py` were **byte-identical**. The only structural
difference between the two trees was that `solviony-ai/solvy/` additionally had
`onboarding/` and `runtime/` subdirectories `tools/solvy/build/` lacked, and confirmed
zero references anywhere in the repo besides itself and this file. The entire
`tools/solvy/` directory (the duplicate tree, plus `solvy.service` and
`solvy_3.0_amd64.deb`, neither referenced anywhere either) has been deleted.

**Superseded by Milestone 3, Task 1:** this PyQt5 `solvy.py` was subsequently
deleted outright, not merely installed correctly -- `solviony-ai/solvy/solvy.py`
no longer exists. The paragraph below describes the state between Prompt A and
Milestone 3 and is kept only so the history reads straight. Milestone 3's own
section is the current account.

This PyQt5 `solvy.py` (now correctly installed via Commit 3, still present at
`solviony-ai/solvy/`) is separate from the new GTK-based Phase 2/3 AI pieces in
`solviony-ai/*.py` (ai_launcher, ai_service, solvy-tray, solvy-cli, solvy-quick) — those
are a newer, different implementation that actually makes real LLM calls; `solvy.py`
has hardcoded string replies. Consolidate per Milestone 3, Task 1.

Additional Solvy defects, confirmed present (in the surviving `solviony-ai/solvy/` tree,
not the now-deleted duplicate):
- `tools/solvy/solvy.service` (now deleted along with the rest of that tree) ran
  `ExecStart=/usr/bin/solvy --daemon` with `Restart=on-failure`; `solvy.py` has no
  argument parsing and opens a Qt window immediately — as a system service with no
  display this crash-loops every few seconds forever. Worth remembering when Milestone 3
  decides whether `solvy.py` itself gets a real daemon mode or gets retired outright.
- `solviony-ai/solvionyx-ai.service` runs `User=root` — confirmed via
  `git grep -l "User=root" -- '*.service'`, the only such unit in the repo. Needs a
  dedicated system user (no shell, no home) per Milestone 3, Task 1.
- `voice/wakeword_engine.py` and `voice/stt_engine.py` (under `solviony-ai/solvy/voice/`)
  both call `recognize_google()` and string-match — not verified line-by-line in this
  pass, but present at the paths the prior draft described. Treat as unverified-but-
  plausible pending a direct read before Milestone 3, Task 3 work begins.

### Missing packages (confirmed via direct read of `build/builder_v6_ultra.sh` lines ~340-378)

Not present anywhere in the main install list or any per-edition `build/config/package-lists/*.list`:
- `packagekit` — without a PackageKit backend, GNOME Software has nothing to install
  with, and nothing handles `application/vnd.debian.binary-package`. **Most likely root
  cause of "downloaded installers cannot be executed."**
- `gdebi-core`, `flatpak`, `gnome-software-plugin-flatpak`
- `python3-secretstorage` (needed for Milestone 2's token storage), `qrencode` (needed
  for the device-flow QR code)
- i386 architecture (`dpkg --add-architecture i386`, confirmed absent) + `steam-installer`,
  `obs-studio`, `mesa-vulkan-drivers:i386`, `libgl1-mesa-dri:i386`, `gamemode`,
  `mangohud` (all Gaming Edition, Milestone 6)

Present and correctly installed: `plymouth`, `plymouth-themes`, `calamares`,
`network-manager`, `python3-pyqt5`, `timeshift`, `unattended-upgrades`,
`apt-listchanges`, `fwupd`, `mesa-vulkan-drivers`. `python3-gi`/`gir1.2-gtk-3.0` are
installed separately inside the chroot later in the script (~line 900), not in the main
list — worth consolidating but not currently broken.

### No OAuth/device-flow/AppStream integration exists

Confirmed via `git grep` across `.py`/`.sh`/`.conf`/`.desktop`: zero references to
`oauth`, `device_code`, `appstream`, or `cloud.solviony` anywhere in this repo. The only
`solviony.com` references are static marketing links (`HOME_URL`, `SUPPORT_URL`,
`STORE_URL`) in the builder script, control-center, and welcome-app. **Milestone 2
(Solviony ID) and Milestone 4's AppStream wiring are both fully greenfield.**

---

## Milestone status (re-derived from the above, not copied from any prior draft)

| # | Scope | State |
|---|---|---|
| 1 | Aurora UI reskin | **STEP 1 (design/AURORA-DESIGN.md) signed off; STEP 2 items c-g built, 2026-09-07 — see "Milestone 1" section below.** Plymouth (a), GRUB (b), Calamares branding (part of h) assessed as already matching the sampled palette closely, left as-is. |
| 2 | Solviony ID + Cloud | **Built, 2026-09-07 — see "Milestone 2" section below.** The `solviony-id/` library the brief assumed already existed (with 16 passing tests) does not exist anywhere in this repo or any repo under Moonbridgesystems/solviony -- confirmed by direct search before writing anything, per this repo's own Prompt-0 discipline. Built from scratch against docs/integration-guide.md's verified API instead. |
| 3 | Solvy AI upgrade | **All 4 tasks done, 2026-09-07 — see "Milestone 3" section below.** Task 3 (voice) ships local wake-word/STT via a dedicated pip venv, first non-apt Python dependency in this repo. |
| 4 | App Store + Labs | **All 4 tasks done, 2026-09-07 — see "Milestone 4" section below.** Task 3 built as a standalone companion app, not a real gnome-software plugin (see below for why). |
| 5 | Update framework | **Built, 2026-09-07 — see "Milestone 5" section below.** |
| 6 | Gaming Edition | **Built, 2026-09-07 — see "Milestone 6" section below.** Gated behind a `GAMING=1` build flag; base ISO unaffected. |
| 7 | Bug fixes | Issue 3 (mmdebstrap/keyring) fixed and confirmed non-recurring in the 2026-09-07 build. **Issue 5 (new, found 2026-09-08): the builder destroyed the real `update-initramfs` and never re-ran `depmod` — fixed, see "Milestone 7" section below.** Root causes for issues 1 and 4 identified above; issue 4 (OOBE autostart flow) still untouched. |

---

## Milestone 1 — Aurora UI Reskin

**STEP 1 (design language, signed off 2026-09-07):** `design/AURORA-DESIGN.md`,
derived by sampling real pixel data from `design/reference/` stills, not eyeballing.
Two conflicts it flagged were resolved by explicit sign-off: ship **light** as the
default `color-scheme` (no dark-mode reference art exists to justify `prefer-dark`),
and build the dock as a **single continuous bottom-center bar** (Dash-to-Dock can't
cheaply produce the concept's two-segment split).

**STEP 2, items (c)-(g) — built.** New `branding/gtk-theme/Solvionyx-Aurora/`
(`index.theme`, `gtk-3.0/gtk.css`, `gnome-shell/gnome-shell.css`) and
`branding/icon-theme/Solvionyx-Aurora/` (inherits Papirus, overrides only the distro
app icon), installed by `builder_v6_ultra.sh` to `/usr/share/themes/Solvionyx-Aurora/`
and `/usr/share/icons/Solvionyx-Aurora/`. Both CSS files were checked for parse errors
with GTK3's own `Gtk.CssProvider` (zero errors); all four `*.gschema.override` files
were compiled together with `glib-compile-schemas --strict` against the real upstream
schema XML (`gsettings-desktop-schemas`, `gnome-shell-extensions`,
`gnome-shell-extension-dashtodock`) — zero errors, no duplicate-key conflicts.

Real finding, not assumed: gnome-shell's own theme is compiled into
`libgnome-shell`'s gresource with **no gschema key of its own** — confirmed by
downloading the actual bookworm `gnome-shell` `.deb` and listing its contents; it
ships no loose theme or gresource file to patch. The brief's "this is gresource work"
is directionally right but the practical, supported mechanism distros actually use is
the stock **User Themes** extension
(`user-theme@gnome-shell-extensions.gcampax.github.com`), packaged in
`gnome-shell-extensions` (confirmed present in bookworm main — added to the package
list, it wasn't there before). Read its actual `extension.js`/`util.js` source
directly rather than assuming its lookup path: it checks `~/.themes`,
`~/.local/share/themes`, then every `XDG_DATA_DIRS` entry + `/themes` — which resolves
to `/usr/share/themes/Solvionyx-Aurora/gnome-shell/gnome-shell.css` for both a normal
user session and GDM's own `gdm` user (no meaningful home directory), so one theme
file legitimately covers the desktop shell, the overview/launcher, the lock screen,
*and* the GDM greeter. Wired via `01-solvionyx-ux.gschema.override`
(`org.gnome.shell.extensions.user-theme.name`, `org.gnome.shell.enabled-extensions`)
for real sessions and a new `/etc/dconf/db/gdm.d/03-solvionyx-shell-theme` profile for
GDM's separate session.

**Two real, pre-existing bugs found and fixed while doing this (not part of the
sign-off items, found along the way):**
- `00-solvionyx-wallpaper.gschema.override` pointed at
  `/usr/share/backgrounds/solvionyx/Background.png` and `Dark BG.png` -- **neither
  file has ever existed in this repo.** The actual tracked asset is
  `branding/wallpapers/aurora-bg.jpg`. The desktop background "worked" anyway only
  because the separate GDM/lock-screen visuals-sync block
  (`builder_v6_ultra.sh` ~line 767) has its own independent fallback that scans the
  directory for the first file present -- the static gschema override never had one and
  was silently broken. Fixed by pointing it at the real filename; also fixed the two
  `AURORA_WALL`/`AURORA_BG` lookup variables that were hardcoded to a different
  nonexistent name (`aurora-default.png`) and only worked via the same fallback scan.
- `02-solvionyx-icons.gschema.override` (generated inline in the builder, not tracked
  as its own file before this) set `icon-theme='Papirus-Dark'` and
  `gtk-theme='Adwaita-dark'`, silently fighting whatever `01-solvionyx-ux` sets for the
  same two keys in the same schema -- and, per STEP 1's finding, fighting the
  light-theme decision itself. Trimmed to only the one key nothing else sets
  (`cursor-theme`).

**Item (h), partial:** `/etc/os-release`'s `LOGO=solvionyx` + the existing
`/usr/share/icons/hicolor/256x256/apps/solvionyx.png` install were checked and are
already correct -- GNOME's About panel resolves `LOGO=` through hicolor regardless of
which icon theme is active, so no change was needed there. Neofetch's
`ascii_distro="auto"` was a real gap though: neofetch's built-in distro database has no
entry for `ID=solvionyx`, so "auto" was silently falling back to a generic/unknown
logo. Replaced with a real ASCII wordmark file and updated `colors=()` to the sampled
accent/teal 256-color approximations.

**Items (a) Plymouth and (b) GRUB — assessed, not changed.** Both already have real
assets (`branding/plymouth/solvionyx-aurora/`, `branding/grub/Solvionyx-Aurora/`) using
a bubble-gradient background and centered fade-in logo that are visually close to the
sampled Aurora palette already; the brief's "~50%" characterization undersold what's
actually there. Left alone rather than redone for the sake of it.

**Not done:** window decoration's centered-icon-next-to-title layout (AURORA-DESIGN.md
Sec 6) needs a custom title widget built into each app's own code, not just theme CSS
-- GtkHeaderBar's CSS has no way to inject a new icon node. Not attempted here; it's
app-level work for Control Center/Welcome/OOBE, not a shared-theme change. Also not
done: visually confirming any of this actually renders correctly in a running GNOME
session -- this environment has no display to boot one on. CSS was checked for parse
errors and gschema for compile errors, which is real verification, but is not the same
as the brief's own "test each theme piece renders" instruction. That step still needs
a real build + VM-with-display boot before this is called fully done.

---

## Milestone 2 — Solviony ID (built 2026-09-07)

**The auth library didn't exist.** The brief's Prompt for this milestone said "the
auth library is already written and tested (solviony-id/, 16 passing tests)... do
not rewrite it." No such directory exists anywhere in this repo, and a search across
every repo under both the `Moonbridgesystems` and `solviony` GitHub orgs found nothing
named `solviony-id` either. Confirmed with the user before writing anything (same
STOP-and-verify discipline as Milestone 4's own "verify the backend exists first").
Built fresh at `solviony_id/` against docs/integration-guide.md's verified API instead
of the assumed pre-built one -- 35 tests (`solviony_id/tests/test_device_flow.py`,
`python3 test_device_flow.py`), all passing against a mocked server, no real network
calls.

**Two real deviations from the brief, both confirmed with the user first:**
- The brief said "GTK3" for the first-boot wizard page. The actual first-boot wizard
  (generated inline in `builder_v6_ultra.sh` before this pass) is a **PyQt5** `QWizard`
  with no "network setup" step either -- both assumptions in the brief didn't match
  this codebase. A GTK3 widget can't embed cleanly into a `QWizard`. Built the sign-in
  page as a native PyQt5 `QWizardPage` instead, positioned after account creation and
  before the final "Ready to Apply" page (the closest real equivalent to "after network
  setup, before finish").
- While at it, extracted that wizard out of the inline heredoc into a tracked,
  testable file: `oobe/solvionyx-oobe.py`. It was previously invisible to any diff
  review. `build/builder_v6_ultra.sh` now installs it via `copy_unix_file` like
  everything else instead of writing it with `tee`.

**Layout:**
```
solviony_id/               -> /usr/lib/solvionyx/solviony_id/ (Task 1)
  session.py                  Session: begin_login/complete_login/status/logout/refresh_if_needed
  device_flow.py               low-level OAuth device-flow HTTP client (stdlib urllib, no requests dep)
  keyring_store.py             token persistence via python3-secretstorage, never plaintext
  qt_widgets.py                 SolvionyIDPage + _LoginWorker -- shared by the OOBE wizard AND
                                Control Center's "Connect" button, so the sign-in flow exists once
  cli.py / agent.py            `solviony-id` command backend / background refresh daemon
  constants.py                  CLIENT_ID (public, no secret -- see Hard Rule 3) and every URL
solviony-id                 -> /usr/bin/solviony-id (Task 1) -- thin wrapper around cli.py
systemd/solviony-id-agent.service -> /usr/lib/systemd/user/ (Task 1) -- a USER unit (never
                                runs as root by construction), enabled globally via
                                `systemctl --global enable` since no prior per-user-unit
                                pattern existed anywhere in this repo to follow instead
oobe/solvionyx-oobe.py       -> /usr/bin/solvionyx-oobe (Task 2) -- extracted wizard + new page
control-center/...           Account section: Connect / status / "Sign out on this device" (Task 3)
```

**Task 3's revocation question, answered from the integration guide itself** (no need
to ask -- it's already documented there): **(b) no revoke endpoint exists.** The button
is labeled "Sign out on this device" with an explanatory line, never "Disconnect
account" -- both in Control Center and in `solviony-id logout`'s own CLI output.

**Task 4 (auto-login detection): no new code needed.** `Session.status()` never makes
a network call -- it only reads what `solviony-id-agent.service` (Task 1) has already
kept fresh in the background. Any component that calls `status()` or
`solviony-id status --json` at its own startup already gets "signed in, no prompt"
for free; Control Center's own `refresh_account()` does exactly this every time it
opens, and that's the pattern anything else should follow, not a new mechanism.

**Not done (as of this section):** Milestone 4's `/api/labs/*` JSON endpoints were still
unverified against the real backend at the time this was written -- confirmed live in
the "Milestone 4" section below. `solviony-id token` is ready for whatever consumes it.

---

## Milestone 3 — Solvy AI (all 4 tasks built 2026-09-07)

**Task 1, consolidation — done.** Deleted the old PyQt5 implementation entirely:
`solviony-ai/solvy/{solvy.py,solvy.desktop,solvy-config.json,__init__.py,ui/}` and
`runtime/solvy-env.sh` (hardcoded string replies; confirmed byte-identical to the
already-deleted `tools/solvy/` duplicate). Also found and deleted a second, unrelated
leftover: `solviony-ai/solvy/solviony-ai/solvy/...` -- a nested, fully unreferenced
duplicate directory tree, unrelated to the Solvy consolidation itself but found while in
there. `voice/` (wake-word/STT engines) relocated to `/opt/solvionyx-ai/voice/` rather
than deleted -- Task 3 replaces their *content*, not this pass.

> **Updated 2026-09-14.** `solvionyx-ai.service` is no longer a system unit at
> all -- see "Solvy: Solviony Cloud" below. The dedicated `solvionyx-ai` system
> user has been removed and the builder deletes a stale one. The paragraph
> immediately below describes the intermediate state.

Kept and fixed:
- `solvionyx-ai.service` ran `User=root`. Now runs as a dedicated `solvionyx-ai` system
  user (`useradd --system --no-create-home --shell /usr/sbin/nologin`, added to the
  builder), with `ProtectSystem=strict`/`ProtectHome=true` added alongside the hardening
  that was already there. `EnvironmentFile=/etc/solvionyx/ai.env` still works unchanged
  -- systemd's manager (root) reads that file before dropping to `User=`, so the new
  unprivileged user never needs read access to it.
- **Real, previously-undiscovered bug found while extracting `copy_unix_file()`'s
  usage:** the Solviony ID and Solvy install blocks (both new, this milestone and the
  last) called `copy_unix_file()` earlier in `builder_v6_ultra.sh` than its own
  definition -- bash cannot call a function before the interpreter has executed its
  `name() { ... }` statement. This would have failed the build the moment either block
  ran. Fixed by moving the definition to the top of the script, alongside `log()`/`fail()`.
- API key storage unified onto the single `/etc/solvionyx/ai.env` path `ai_service.py`
  already used (previously also `/etc/solvionyx/ai/keys/{openai,gemini}.key`, read by
  the now-deleted `solvy-env.sh`). `solvy-onboarding.py` (a real, working 95-line GTK
  dialog -- deliberately left alone during the earlier dead-code pass specifically
  pending this decision) is kept and repurposed onto the new path, via a new pkexec
  helper: `solviony-ai/solvy-ai-set-keys`, authorized by a new polkit rule
  (`49-solvionyx-ai.rules`, mirroring the existing `49-solvionyx-oobe.rules` pattern).
  Keys are piped over stdin, never passed as argv, so they never appear in `ps aux` /
  `/proc/<pid>/cmdline` while pkexec runs. **This dialog was doubly inert before this
  fix**, independent of the key-path question: (a) it ran as the regular logged-in user
  and tried to write directly to root-owned `/etc/solvionyx/` and remove a file under
  root-owned `/etc/xdg/autostart/` -- neither ever actually worked; (b) nothing anywhere
  in this repo ever created `/var/lib/solvionyx/first-boot`, the flag this dialog's own
  `main()` requires to do anything at all. Fixed (b) by having `apply-setup` (OOBE) touch
  that flag right after account creation, alongside its own completion marker.

**Task 2, assistant quality — done**, all in `ai_service.py` (11 new tests,
`solviony-ai/test_ai_service.py`):
- Conversation history added (`ConversationHistory`, bounded to the last 10 turns) --
  there was none. One shared history per service process, not per-client: every
  consumer (CLI/GUI/tray/quick-dialog) already talks to the same local service with no
  way to distinguish callers, so a per-session store would need infrastructure nothing
  here has.
- Model `gpt-3.5-turbo` -> `gpt-4o-mini`; `max_tokens` 150 -> 1024.
- Network-readiness check no longer pings `google.com` -- checks `solviony.com` instead.
- Added a system prompt establishing OS identity ("You are Solvy... running on
  Solvionyx OS..."), included on every OpenAI/Gemini call.
- **OpenAI -> Gemini fallback: verified already correct, not changed.** The brief
  described this as falling back "on failure, not just on missing key" -- read the
  actual code: `query_openai()` already catches every exception and returns `None`
  regardless of cause (bad key, rate limit, malformed response, network failure), and
  `process_query()` already falls through to Gemini on that `None`, not on key absence.
  Confirmed with a test that forces an OpenAI network error and asserts Gemini still
  gets called. Not fixing something that already works would have been the actual
  mistake here.

**Task 3, voice — built, 2026-09-07.** The brief calls this "not negotiable": the old
`wakeword_engine.py`/`stt_engine.py` called `recognize_google()` on every listen cycle,
meaning an always-on "Hey Solvy" would have streamed live mic audio to Google
continuously. Replaced with **openWakeWord** (wake-word, local ONNX model via
onnxruntime) + **vosk** (STT after wake, local Kaldi model) -- confirmed zero network
calls in the hot path by reading both libraries' actual source, not assumed.

None of openwakeword/onnxruntime/vosk are packaged in Debian bookworm at all (checked
directly against the real Packages index) -- this is the first non-apt-packaged Python
dependency anywhere in this repo. Installed into a dedicated
`/opt/solvionyx-ai/voice-venv/` (not system Python, `--system-site-packages` so it can
still see apt-installed `python3-pyaudio`/`python3-gi`), built and tested for real in
the Lima VM before any of this was written into the builder script:
- `openwakeword.model.Model` loads a real pretrained ONNX model and correctly scores
  synthetic silence/noise frames at the exact 1280-sample/80ms/16kHz chunk size its API
  requires.
- `vosk.KaldiRecognizer` correctly transcribes a real TTS-generated test utterance
  end-to-end (imperfectly, as expected for synthesized speech, but the pipeline itself
  -- model load, `AcceptWaveform`, `FinalResult` JSON -- is real, not mocked).
- `pyttsx3` (existing `tts_engine.py`, kept as-is) was found to be silently broken in
  every prior build: its espeak-ng backend shells out to `aplay` for playback, and
  `alsa-utils` was never in the package list. Fixed by adding it -- this is a real,
  previously-undiscovered bug affecting every edition, not scoped to voice specifically.

**Real size correction, surfaced to the user before building, per the brief's own "if a
local engine will not fit the image size budget, tell me and we decide together" rule.**
The initial estimate (~70-100MB) was wrong: `openwakeword`'s own `__init__.py`
unconditionally imports a training-only helper (`train_custom_verifier`) that pulls in
scipy + scikit-learn -- 158MB combined -- even though this codebase only ever calls
`openwakeword.model.Model` for inference. Verified real installed sizes: onnxruntime
66M, numpy 43M, vosk 25M, vosk model 68M, scipy 109M, scikit-learn 49M. Asked the user;
they chose to patch out the one dead import line during the build (`sed`-removing it
from the installed `__init__.py`) rather than ship the full unmodified chain -- confirmed
working afterward with neither scipy nor scikit-learn installed at all. Real total
added to the image: ~190MB venv + ~68MB vosk model.

**Wake phrase, stated honestly rather than implied:** openWakeWord ships pretrained
models for a fixed set of phrases (alexa, hey_jarvis, hey_mycroft, timer, weather) --
there is no "Hey Solvy" pretrained model, and training a genuine custom one needs
openWakeWord's own synthetic-data training pipeline, well out of scope for this pass.
Ships with **"Hey Jarvis"** as the actual detected phrase; `wakeword_engine.py`'s
`DEFAULT_WAKE_PHRASE_DISPLAY_NAME` exists specifically so every UI surface shows the
real phrase rather than falsely claiming "Hey Solvy" already works.

New `solvy-voice-agent.service` (systemd `--user` unit, same reasoning as
`solviony-id-agent`/the update agent -- needs a real session's PulseAudio/PipeWire and
mic access, never a system service). `voice_agent.py` orchestrates: wake detection ->
visible "Listening..." notification (the brief's own requirement, shown for local STT
too, not just the cloud opt-in, since the actual concern is "is the mic recording") ->
record until openWakeWord's own bundled VAD detects silence -> transcribe (local vosk
by default; only `SOLVY_CLOUD_STT=1` in `/etc/solvionyx/voice.env` opts into
`recognize_google()`, unreachable otherwise) -> send text to `ai_service.py`'s existing
`/query` endpoint (reuses Milestone 3 Task 2's LLM/history logic verbatim, no
duplication) -> speak the reply via the existing `tts_engine.py`. Never executes
LLM-generated shell commands -- the AI service's response text is only ever
displayed/spoken here, matching Task 4's existing rule. 15 new unit tests across
`wakeword_engine.py`/`stt_engine.py`/`voice_agent.py`'s testable logic (real model
inference for the wake-word tests, mocked network/gi for the rest) -- run inside the
voice-agent venv, not on a bare macOS dev machine.

**Task 4, desktop integration — already satisfied, verified not assumed.** Tray icon
(`solvy-tray.py` + autostart `.desktop`), launcher entry (`solvionyx-ai.desktop`),
background service (`solvionyx-ai.service`), and the quick-ask dialog
(`solvy-quick.py`) all already existed and correctly reference each other's real
install paths -- no new code needed. Directly verified the "never execute LLM-generated
shell commands" requirement rather than assuming it: grepped every Solvy-adjacent file
for `subprocess`/`os.system`/`eval`/`exec` -- the only two calls found
(`solvy-tray.py` launching `solvy-quick.py`/`ai_launcher.py`) use fixed argument lists
with no shell interpretation and no AI-response content anywhere near them.

---

## Milestone 4 — App Store + Labs (all 4 tasks built 2026-09-07)

**Task 1, verify the backend exists — done, all four routes are live.** The brief's
"last known state" (`php artisan route:list --path=labs` returning only web/session
routes) is stale; the backend has since been deployed with the documented API. Tested
directly with curl against the real `solviony.com`, 2026-09-07:

| Endpoint | Result |
|---|---|
| `GET /api/labs/apps` | `200`, real JSON (one live app currently: `solviony-hub`, `price_cents: 0`) |
| `GET /api/labs/user/entitlements` | `401 {"message":"Unauthenticated."}` — route exists, needs a token |
| `POST /api/labs/apps/{id}/purchase` | `401` once sent with a normal `User-Agent`/`Accept: application/json` — route exists |
| `GET /api/labs/apps/{id}/download` | `401 {"message":"Unauthenticated."}` — route exists, needs a token |
| `GET /labs/appstream.xml` (Task 2's feed) | `200`, real AppStream XML, public, no auth |

One false alarm worth recording: the bare `curl -X POST .../purchase` with no headers
came back `403` with an Apache-branded error page, not Laravel's JSON error shape --
that's a WAF/server-level trip on a header-less scripted request, not a missing route.
Re-sent with a real `User-Agent` and `Accept: application/json` and it returned the
same `401 Unauthenticated` JSON as the other protected endpoints. Not a defect to fix
here; noted so a future check doesn't misread it as "route missing" again.

Conclusion: no STOP condition. Safe to build Task 3's client against these endpoints
exactly as documented in `docs/integration-guide.md`.

**Task 2, AppStream feed — done.** `builder_v6_ultra.sh`'s existing GNOME-edition visual
sync block (the one that already writes `/etc/dconf/db/local.d/02-solvionyx-desktop` and
calls `dconf update`) now also writes `/etc/dconf/db/local.d/00-solviony-appstream` with
`external-appstream-urls=['https://solviony.com/labs/appstream.xml']`, per the brief's
exact spec. Reused the existing `dconf update || true` call rather than adding a second
one. This alone makes the one currently-published Labs app (`solviony-hub`) browsable
and installable in GNOME Software with zero custom client code -- confirmed the feed's
`price_cents: 0` app has no purchase gate to worry about yet.

**Task 3, paid apps — built, as a standalone companion app, not a gnome-software
fork.** The brief's literal architecture ("custom install logic in a Software client
fork") needs a real `GsPlugin` -- a compiled C shared object built against
gnome-software's own versioned ABI via meson. That's out of reach for this codebase's
actual toolchain (a bash build script with no C build infrastructure of any kind), and
attempting a throwaway one would burn a lot of effort without a working result. Asked
the user how to proceed rather than silently picking a smaller scope; they chose the
companion-app path.

New `solviony-store/`:
- **`labs_client.py`** -- stdlib-urllib HTTP client for the three authenticated
  endpoints, mirroring `solviony_id/device_flow.py`'s exact style. Honest caveat, in the
  module's own docstring: endpoint *existence* was verified live (Task 1, above), but
  there's no test Solviony ID account with real entitlements available in this
  environment, so the authenticated response *shapes*
  (`entitled_app_ids`/`checkout_url`/`download_url`) are inferred from the brief's own
  description and Stripe's standard Checkout response, not confirmed against a real
  payload. Recheck before relying on this in anger. 8 unit tests, mocked urllib.
- **`purchase.py`** -- the actual flow: entitlements check -> not entitled: `purchase`
  and open the Stripe Checkout URL in a browser, or entitled: `download` and open that
  URL. Auth via `solviony-id token`, reusing Milestone 2's existing sign-in dialog
  (`solviony_id.qt_widgets.run_standalone_sign_in_dialog`) if not signed in, rather than
  building a second auth UI. Every failure path (network, 401, and the brief's own
  expected "Stripe isn't configured yet" case) shows one message box and returns --
  verified for real with a headless (`QT_QPA_PLATFORM=offscreen`) run of all three
  branches (declined sign-in, purchase failure, successful entitled download opening
  the right URL), not just read for correctness.
- **The actual trigger point is the Solviony Store *website*, not GNOME Software's own
  UI** -- GNOME Software has no supported extension point for "this app costs money,
  redirect somewhere else" without the plugin described above. `store.solviony.com`'s
  own "Buy"/"Download" button for a paid app is meant to link to
  `solviony-store://purchase/<app-id>`; a new `.desktop` file
  (`solviony-store-purchase.desktop`, `MimeType=x-scheme-handler/solviony-store;`)
  registers this repo's helper as that URI scheme's system-wide default handler via
  `/usr/share/applications/mimeapps.list`'s `[Default Applications]` section --
  confirmed working with a real `xdg-mime query default` test, not assumed (`xdg-mime
  default` itself, which only writes a *per-user* `~/.config/mimeapps.list`, would not
  have worked from inside the build chroot, which has no meaningful user/HOME at build
  time -- caught before shipping a no-op).

**Task 4, UI and functionality.** GNOME Software 43 already provides search, package
installation (via PackageKit, already wired), and update checking (Milestone 5, above)
out of the box -- "modern interface... faster loading... improved app pages" would need
the same real fork Task 3's architecture question already ruled out, so this stays
scoped to what's actually achievable: consistent rebranding. Real, previously-existing
gap found and fixed: `branding/store/solviony-store.desktop` (`Name=Solviony Store`,
`Exec=gnome-software`, `Icon=software-store`) already existed in the repo but was never
installed anywhere -- the builder only ever set `NoDisplay=true` on GNOME Software's
own launcher, which means there was no visible way to open GNOME Software's actual
install/search/update UI at all before this fix (Control Center's "Store" button just
opens the marketing website). Wired the existing asset in; confirmed `Icon=software-store`
actually resolves by downloading the real bookworm `papirus-icon-theme` package and
checking -- it's there at every standard size (and `gnome-software.svg` is itself a
symlink to it), so no new icon asset was needed.

---

## Milestone 5 — System Update Framework (built 2026-09-07)

New `update-manager/`, all real, tested code -- not scaffolding:

- **`pk_updates.py`** -- PackageKit wrapper via `python3-gi`, per the brief's own
  instruction ("do not write a second package manager"). Every method/enum/property
  name was checked against the real `PackageKitGlib` 1.0 GI typelib by introspecting it
  live (`dir()`, `list_properties()`), not assumed from general knowledge -- this
  caught a real PyGObject marshaling quirk (a `progress_callback` paired with an empty
  tuple `progress_user_data` must not declare a third `user_data` positional, or every
  progress tick raises a `TypeError`) and confirmed `get_error_code()`/`get_exit_code()`
  semantics, the `restart` property lives on `Pk.RequireRestart` as a GObject property
  rather than a named getter, and more. `check_for_updates()` was run against the real
  PackageKit daemon in the Lima VM before being trusted (found 33 real pending updates).
  9 unit tests (`update-manager/tests/test_pk_updates.py`), covering the
  results/error-handling logic with fakes, not the real async plumbing (that part was
  verified by hand against the live daemon instead, documented above).
- **`history_store.py`** -- SQLite at `/var/lib/solvionyx/update-history.db`, per the
  brief. 4 unit tests, pure stdlib, run anywhere.
- **`org.solvionyx.updates.gschema.xml`** -- check-frequency (enum), auto-download
  (bool), auto-install-security (bool, off by default -- see the schema's own
  description for why: unattended-upgrades may already handle this at the apt level,
  and this key is an independent, redundant-but-safe opt-in, not a replacement),
  metered-behavior (enum). Compiled and read back with `gsettings` against the real
  schema in the Lima VM to confirm the defaults are correct, not just that it compiles.
- **`solvionyx-update-agent.py`** + **`.timer`/`.service`** -- a `systemd --user` timer
  (not a system unit -- PackageKit does its own polkit-based privilege escalation, this
  never needs root, same reasoning as `solviony-id-agent`). Fires hourly, the script
  itself decides whether to actually do anything based on the user's own
  `check-frequency`, matching how `fwupd-refresh.timer` behaves upstream. Sends a
  dismissible libnotify notification when updates are found, and a separate one with a
  "Restart Now" action (no forced modal) if a security auto-install reports a required
  restart -- both wrapped so a missing/not-yet-running notification daemon (a real
  failure mode for a --user timer that can fire before a graphical session exists)
  degrades to a journal line instead of crashing the whole run before the actual
  download/install logic executes.
- **Control Center "Updates" section** -- status line, Check Now / Install All buttons,
  inline preferences bound to the new gsettings schema, last-3-updates history line.

**Real bug found and fixed by testing, not assumed to work:** the first version of the
Control Center integration called `pk_updates.check_for_updates()` directly from inside
a `QThread`, mirroring `solviony_id/qt_widgets.py`'s `_LoginWorker` pattern. It hung
forever, every time, confirmed by an isolated reproduction (a bare `QThread` doing
nothing but that one call never returns, while the exact same call from a plain script
thread returns in under a second). Root cause: PackageKitGlib's async completion
dispatches onto whatever GLib main context was current when its D-Bus connection was
established, which doesn't reliably line up with a plain QThread's own default context
the way it does for a fresh process. Fixed by adding **`update-manager/cli.py`** (a
`check`/`install` JSON CLI, installed as `/usr/bin/solvionyx-updates`) and having
Control Center's worker thread shell out to it and parse JSON, instead of importing
`pk_updates` directly -- the exact same shape as `solviony_id_status()` already uses
elsewhere in this same file for `solviony-id status --json`, for what turned out to be
the same underlying reason (keeping GLib-main-loop-owning code in its own process
rather than sharing a GUI thread's threading model). Re-verified end-to-end afterward
with a real headless (`QT_QPA_PLATFORM=offscreen`) instantiation of `ControlCenter` in
the Lima VM: gsettings preferences load correctly, the async check genuinely completes,
and the status label and Install button end up in the correct state.

**Not done:** update-agent's notification/restart-prompt code is verified by reading
and by confirming graceful degradation when no notification daemon is reachable, but
not by watching a real notification actually appear on a real desktop -- no display in
this environment. Package downgrade/rollback from update history isn't implemented;
the brief only asked to show what/when/from-to, not to act on it.

---

## Milestone 6 — Gaming Edition (built 2026-09-07)

Gated behind `GAMING=1`, a new second positional argument to `builder_v6_ultra.sh`
(`./builder_v6_ultra.sh gnome 1`), following the exact same mechanism `EDITION` already
uses -- positional arg with a default, gated with plain string-comparison `if` blocks --
per the brief's explicit "do not invent a new mechanism" instruction. Defaults to `0`;
every existing CI invocation (`release_iso.yml`, `build_all_editions.yml`) only ever
passes one positional arg today, so this is fully backward compatible -- the base ISO
is byte-for-byte unaffected unless a caller explicitly opts in.

When `GAMING=1`:
- `dpkg --add-architecture i386` + `apt-get update` inside the chroot, then
  `steam-installer` (contrib, confirmed packaged in bookworm), `obs-studio`, `gamemode`,
  `mangohud`, and the i386 counterparts of the Mesa packages already in the base list
  (`mesa-vulkan-drivers:i386`, `libgl1-mesa-dri:i386`). `sources.list` already enables
  `main contrib non-free non-free-firmware` (set earlier in the script, for
  `firmware-linux-nonfree`) -- confirmed before writing this block that no sources.list
  change was needed for `steam-installer`'s `contrib` section.
- **NVIDIA: deliberately not baked into the image** -- discussed with the user first.
  `nvidia-kernel-dkms` compiles kernel modules against the kernel that's actually
  running at install time, which doesn't work inside an offline chroot build (there is
  no "running kernel" until the ISO boots). Documented as a one-time post-boot
  `sudo apt install nvidia-driver && sudo reboot` in a new
  `/usr/share/doc/solvionyx-gaming/README` instead of fighting DKMS-in-chroot-build.
  AMD/Intel already work via the Mesa packages, no driver step needed.
- **One sysctl tweak, with a real citation, not a grab-bag:** `vm.max_map_count =
  2147483642`. Verified via web search before writing this, not from memory: this is
  the exact value SteamOS/Steam Deck ships by default, adopted by Fedora, Arch, and
  Ubuntu specifically to let memory-mapping-heavy game engines (id Tech titles, some
  Unreal Engine games run through Proton) avoid crashing --
  [Phoronix](https://www.phoronix.com/news/Fedora-39-VM-Max-Map-Count),
  [GamingOnLinux](https://www.gamingonlinux.com/2024/04/arch-linux-changes-vmmax-map-count-to-match-fedora-ubuntu-for-better-gaming/).
  No other sysctl values were added -- per the brief's own "anything you cannot justify,
  leave out" rule, this is the only one with a citable, specific justification.
- **Steam Play (Proton):** ships through Steam itself, not a separate OS package --
  documented in the same README as a one-time Steam Settings toggle, per the brief.
- **Performance tools, justified individually, not as a bundle:** `gamemode` applies
  its tuning (CPU governor, I/O priority, GPU performance level, screensaver inhibit)
  dynamically, only while a game invoked via `gamemoderun` is actually running, and
  reverts automatically on exit -- this is why the image ships `gamemode` itself rather
  than a second, permanent, always-on sysctl file duplicating what it already does
  correctly and temporarily. `mangohud` is an opt-in overlay (FPS/frametime/temps), not
  a performance change on its own.

**Not done:** actually booting a gaming-edition ISO and confirming Steam/OBS/gamemode
launch correctly on real or virtualized GPU hardware -- this environment has no
display and the Lima VM's virtualized GPU isn't representative of a real gaming
target. The package list and sysctl value are verified against real bookworm/i386
package indices and a real external citation, not assumed, but a real boot test still
needs to happen before calling this milestone fully proven.

---

## Milestone 7 — Issue 5: builder shipped a stubbed `update-initramfs` (fixed 2026-09-08)

Found while tearing down the halted 2026-09-07 ISO build. Full forensics are in
`BUILD-STATE.md`; this is the summary and the fix.

**Symptom.** The chroot reached the squashfs/EFI stage looking healthy, but
`/usr/sbin/update-initramfs` was a live symlink to `/bin/true`, and `/initrd.img`
dangled at a `-52` initramfs that was never generated. An ISO from that chroot
would boot a kernel with no initrd.

(A further claim that `modules.dep` was missing for both kernels was **retracted
2026-09-08**: it came from `ls .../lib/modules/*/modules.dep`, whose glob was
expanded by an unprivileged shell that cannot read `/root`, so it reported "No
such file" regardless of the truth. Expand such globs under `sudo sh -c`.)

**Why the obvious check missed it.** `dpkg-divert --list` inside the chroot came
back completely clean — all five remaining diversions were normal package-owned
ones (`live-tools`, `dictionaries-common`, `dash`, `firefox-esr`). The builder
disables these tools *two* ways: a dpkg diversion **and** a `/bin/true` symlink.
Only the diversion half was restored, and a symlink is invisible to
`dpkg-divert --list`. **Do not use the diversion list alone to judge whether a
chroot is mid-stage.**

**Root cause.** `dpkg-divert --remove` *without* `--rename` drops the diversion
record but leaves the real binary parked at `*.disabled`; the next line then
`rm -f`'d that parked binary, deleting the only copy while the `/bin/true` stub
stayed at the real path. The restore block later had nothing left to restore,
and its `|| true` meant it failed silently. `depmod` was restored correctly by
luck of ordering, but nothing ever re-ran `depmod -a`, so the module dependency
files were never built.

**Fix** (all in `build/builder_v6_ultra.sh`):

1. The two "clear the conflicting diversion" sites now **preserve** the parked
   binary (`mv` to `*.real-backup`) instead of deleting it.
2. `restore_kernel_tool()` replaces the two ad-hoc restore stanzas. It restores
   via `--remove --rename`, falls back to `*.real-backup`, falls back again to
   `apt-get install --reinstall` of the owning package, and then **hard-fails
   the build** if the tool is still missing or still resolves to `/bin/true`.
3. `depmod -a` now runs for every installed kernel *before* any initramfs is
   generated (`update-initramfs` cannot resolve module deps without it).
4. A verification gate after initramfs generation fails the build unless every
   installed kernel has both `modules.dep` and a matching `/boot/initrd.img-*`,
   and `/initrd.img` resolves.
5. Fixed `[ -f /boot/initrd.img-* ]`, which threw "too many arguments" with more
   than one kernel installed and silently skipped the live-boot hook check.

The failure mode was silent by construction, so points 2 and 4 are deliberately
`exit 1` rather than warnings.

---

## Integration targets (Milestone 2 and 4)

Full detail in `docs/integration-guide.md` (sanitized — client secret removed, see Hard
Rule 3). Summary:

- **Solviony ID:** OAuth 2.0 Device Authorization Grant against `https://solviony.com`.
  Endpoints: `/oauth/device/code`, `/oauth/device/authorize`, `/oauth/token`,
  `/api/user`. Client ID `a240a20e-0c62-4798-adb3-4ccdaf5b6d36` is not sensitive and can
  live in OS config; **no client secret belongs in this repo** (see Hard Rule 3).
- **Solviony Cloud:** exchange the ID token via
  `POST https://cloud.solviony.com/api/auth/device-token` for a Sanctum token, then use
  that for all Drive/Sync/Mail calls. Register the device via `/api/sync/register` with
  `platform: "solvionyx_os"`.
- **Labs / App Store:** AppStream collection feed at
  `https://solviony.com/labs/appstream.xml`, public, no auth — confirmed genuinely
  public. Wired into GNOME Software via a dconf override at
  `/etc/dconf/db/local.d/00-solviony-appstream` (built, Milestone 4 Task 2). **The JSON
  API endpoints for entitlements/purchase/download (`/api/labs/*`) are now confirmed
  live** — verified directly with curl against production, 2026-09-07, see "Milestone 4"
  section above. All four return their expected authenticated/public shape; safe to
  build Task 3's client against them.

**Token storage:** OS keyring (libsecret / kernel keyring). Never a plaintext config
file.

**No staging environment exists.** Everything runs against production. Test with a
disposable Solviony ID account.

---

## Where the prior analysis was wrong

For anyone comparing this file to an earlier draft: the earlier draft claimed the
Secure Boot signing key "was previously leaked... and has been rotated." **This was false
at the time this file was first checked** — `db.crt.b64`, `db.key.b64`, `secureboot/db.crt`,
and `secureboot/db.key` were all still tracked in git (since untracked, see Hard Rule 1 --
still not rotated), and decoding them confirmed a real, internally-consistent 4096-bit
key pair, not a placeholder. It also undercounted the
CRLF problem by roughly 17x (7 files claimed vs. 120+ found). Both discrepancies are
exactly why Milestone 0 (recon) exists — re-verify claims like these against the actual
repo before building on top of them, rather than trusting a prior write-up.

---

## Conventions

- Shell: `#!/bin/bash`, `set -euo pipefail`, LF endings.
- Python: stdlib-first. The chroot has `python3`, `python3-pyqt5`, `python3-gi`,
  `gir1.2-gtk-3.0`. Anything else must be added to the package list.
- New files copied into the chroot go through `copy_unix_file` or an equivalent that
  strips CR and sets an explicit mode.
- Canonical install prefix (target state, not yet consistent): `/usr/share/solvionyx/`.
  `/opt/solvionyx-ai/` is the separate, already-consistent prefix for the Phase 2/3 AI
  pieces — leave that one alone.
- Systemd units: no `User=root` for network-facing services.

## Testing

There is no test suite. Verification is: build the ISO, boot it in a VM, check the
thing. A full build takes 30-60 minutes, so batch changes rather than iterating one at
a time. Build environment for this session: a Lima VM (`solvionyx-build`, Ubuntu 24.04)
with `debootstrap`/`squashfs-tools`/`xorriso`/`sbsigntool`/`dosfstools`/`xz-utils`
installed, with its own native clone at `~/Solvionyx-OS` inside the VM (chroot/device-
node work needs a real Linux filesystem, not a host-shared mount).

For quick checks that don't need a full build, inspect the chroot directly after the
package stage rather than rebuilding from scratch.

---

## Solvy: Solviony Cloud as the default provider (2026-09-14)

Solvy authenticated as nobody. It read a machine-wide OpenAI or Gemini key from
`/etc/solvionyx/ai.env`, which no shipped image has — builds log `ai.env not
found` — so every install answered every question with "No API keys configured",
behind a first-run dialog asking the user to paste their own key. The flagship
feature shipped switched off.

It now tries **Solviony Cloud first**, sending the conversation to
`CLOUD_AI_CHAT_URL` with the Sanctum bearer token `solviony_id` already obtains
through the device flow. Bring-your-own-key is the fallback, not the path.

**The OS holds no model-provider key of its own, and must not.** One shipped in
the image is the same extractable credential on every install with an unbounded
bill attached — the same class of mistake as Hard Rule 1's Secure Boot key.

**`solvionyx-ai.service` is a per-user unit now, not a system unit.** This was
forced, not stylistic:

- the Solviony ID token lives in the **user's** keyring, which a system service
  running as another account cannot read — the cloud provider is impossible in
  the old shape, not merely awkward;
- it listened on `127.0.0.1:8765` with **no authentication**. Tolerable while it
  held one machine-wide key; with a per-user token it means one local user
  spending another's quota and reading their conversation history.

So: one instance per session, listening on a socket in `$XDG_RUNTIME_DIR` (0700
by the kernel, 0600 on the socket). Isolation from filesystem permissions rather
than from an access check. No fixed TCP port for two logins to collide on. Every
front end reaches it through `solviony-ai/solvy_endpoint.py`; nothing should
hard-code a URL again.

**Still outstanding:** `POST /api/ai/chat` on `cloud.solviony.com` does not
exist. Cloud exposes auth and sync only. A 404 is treated as "provider
unavailable" and falls through, so this ships safely before the endpoint does —
but until it exists, Solvy tells the user it cannot reach the cloud. Per Hard
Rule 5 that endpoint is not this repo's to build.

## Build reproducibility (2026-09-14)

`build/builder_v6_ultra.sh` re-execs from a snapshot of itself **and copies the
whole repo to a temp tree**, pointing `REPO_ROOT` there.

Both halves were learned the hard way. bash reads a script incrementally from an
open descriptor, so editing it mid-build shifts bytes under the running shell —
one build stepped straight over a newly inserted install step and logged the
steps either side of it. And the builder reads `branding/`, `welcome-app/`,
`solviony-ai/` from the working tree at whatever moment each copy step runs, so
editing assets mid-build mixes versions — one build installed a *user* unit into
`/etc/systemd/system` because the file was rewritten between the snapshot and
the copy.

Do not remove either guard. Editing the tree during a build is now safe, which
is the point.

## Testing

Three harnesses, all runnable without booting:

- `build/test_iso.sh <iso>` — mounts the image and its squashfs and asserts ~70
  things: boot path, kernel *inside* the squashfs, installer scripts, theme and
  extension wiring, dconf databases, stylesheet parsing, de-branding. Exit
  status is the failure count.
- `build/check_shell_extensions.sh` — loads the real St/Clutter typelibs and
  flags `this.<prop> = new X()` where the property's GType rejects X. It checks
  **types, not names**: an earlier name-only version failed a build on correct
  upstream code.
- `build/test_welcome_app.sh` — runs the Welcome screen under Xvfb through
  `Gtk.Application.run()` and counts *mapped* widgets. It must drive the real
  activation path: an earlier harness called `show_all()` itself and so passed
  while the shipped app rendered an empty window.

---

## The login screen was never themed (found and fixed 2026-09-15)

For weeks the greeter showed Solvionyx branding on a stock GNOME grey
background, and every rule written for `.login-dialog`, the glass panel, the
password entry and the avatar ring did nothing. The CSS was fine. It was never
loaded.

**`gnome-shell/ui/extensionSystem.js`:**

```js
sessionModes: meta['session-modes'] ? meta['session-modes'] : ['user'],
```

and `_extensionSupportsSessionMode()` enables an extension only in a mode its
manifest names. Debian's `gnome-shell-extensions` ships **User Themes with no
`session-modes` key at all** — so it defaults to `['user']`, is never enabled
in the greeter's `gdm` mode, and User Themes is the *only* supported way to
replace gnome-shell's compiled-in stylesheet. The greeter therefore kept
`#lockDialogGroup`'s stock `#2e3436` plus `noise-texture.png`.

`solvionyx-greeter` *did* load, because it declares its own session-modes —
which is exactly why the branding appeared on an otherwise untouched screen
and made the theme look like it was working.

Two further facts, both extracted from the real `libgnome-shell.so` rather
than assumed:

- **`layout.js`'s `_updateBackgrounds()` returns early on
  `Main.sessionMode.isGreeter`.** The greeter creates no `BackgroundManager`
  at all, and `gdm/loginDialog.js` contains the string "background" zero
  times. So `org.gnome.desktop.background` in the gdm dconf profile cannot
  reach the login screen: the wallpaper **must** come from CSS on
  `.login-dialog`.
- **Use a relative `url()` in shell CSS.** St resolves it against the
  directory of the stylesheet that declared it, which is how every shell theme
  ships artwork. The absolute `file:///usr/share/backgrounds/...` form left the
  greeter rendering a flat dark rectangle. The backgrounds are now installed
  beside `gnome-shell.css` and `test_iso.sh` resolves every `url()` it finds.

The fix is a `dpkg-divert` of User Themes' `metadata.json` (in
`solvionyx-shell`'s maintainer scripts) adding `["user", "gdm",
"unlock-dialog"]`. A diversion, not an in-place edit: a diversion survives
`gnome-shell-extensions` being upgraded and is undone on removal.

## Solvy's "Service not running" was a race, not a failure

`ai_service.py`'s `main()` probed the network for **up to 30 seconds before
binding its socket**. Every Solvy front end decides the service is alive by
connecting to that socket, and `solvy_endpoint.ensure_running()` allowed ~6
seconds. A service sitting in that loop is, from outside, indistinguishable
from one that failed to start.

Measured: **33.73 s** to first answer pre-fix, **0.16 s** after moving the bind
ahead of the probe. `solviony-ai/test_service_bind.py` reproduces it by
pointing `NETWORK_CHECK_URL` at 203.0.113.0/24 (RFC 5737 TEST-NET-3,
guaranteed unroutable) so the probe is slow on any machine, not just one with
broken DNS.

Related: `AIService.__init__` runs at import time and read the user's keyring
(libsecret over the session bus) to decide whether Solviony ID was available.
At the moment a user unit reaches `default.target`, gnome-keyring may not be
up, and a D-Bus call to a starting service *blocks* rather than failing — a
hang on the startup path that no `try/except` catches. That probe is now on a
background thread.

## Updates ship as packages now (2026-09-15)

`packaging/` builds eight `.deb`s and a signed APT repo. See
`packaging/README.md`. The important part in one line:

> The update mechanism was never missing. The packages were.

`builder_v6_ultra.sh` installs those packages into the chroot **after** its
existing copy blocks, so dpkg takes ownership of paths that were already
correct, and a failure there cannot leave the image missing files. It **can**
leave it half-configured — an unpacked-but-unconfigured `solvionyx-shell`
means User Themes' `metadata.json` is diverted away with no replacement — so
those gates `exit 1` rather than warn.

**The repo signing key never lives in this repository.** `publish-repo.sh`
keeps the secret half in `$SOLVIONYX_REPO_GNUPGHOME` and exports only the
public keyring into `packaging/keys/`, refusing to write a file whose first
OpenPGP packet is a secret-key packet. Same rule as Hard Rule 1.

## Two operational mistakes worth not repeating

- **Never `pkill -f <string>` when that string is in your own command line.**
  `pkill -f builder_v6_ultra` from an `ssh ... 'bash -c "... builder_v6_ultra ..."'`
  kills the ssh session too, so you cannot tell whether the target died. Kill
  by PID.
- **Never hand-`umount -l` a builder's chroot mounts.** Lazily detaching
  `$CHROOT/dev` while `dev/pts` and `dev/shm` are still mounted under it leaves
  `rm -rf "$BUILD_DIR"` unable to finish, the next bootstrap lands in a
  half-deleted tree, and the build dies with `/dev/null: No such file or
  directory` deep inside package installation. Let `umount_chroot_fs` do it,
  or `umount -R` then verify `mount | grep solvionyx_build` is empty before
  removing anything.

---

## Solviony Cloud auth has never worked (found 2026-09-15)

`personal_access_tokens` does not exist in the `solviony_cloud` database.
Sanctum's migration was never published into `database/migrations`, and
`migrate:status` reports nothing pending because the package's own copy is not
being loaded. `Schema::hasTable('personal_access_tokens')` returns **false**.

Every route behind `auth:sanctum` on `cloud.solviony.com` depends on that
table — Drive, Files, Folders, Mail, Sync, Notifications, `/api/user` — and so
does `POST /api/auth/device-token`, whose `$user->createToken(...)` writes to
it. That is the endpoint Solvionyx OS calls to exchange a Solviony ID token
for a Cloud token.

**So no Solvionyx machine has ever successfully talked to Cloud, and none
could have.** Solvy reporting "cloud unavailable" was never about the missing
`/api/ai/chat` endpoint; the authentication underneath it was broken the whole
time. Anything that assumed the Cloud integration was merely unfinished rather
than non-functional should be re-checked against that.

Fix and verification: `docs/server-fixes/cloud-ai-chat/README.md`. One
migration, run with an explicit `--path` so it cannot pull in unrelated
pending migrations.

**How it was found, because the method generalises:** probe a protected route
with a deliberately INVALID token and check the status code. A bad token must
produce 401. It produced 500, and so did a pre-existing route, which
immediately separated "my new code is wrong" from "this application is
broken". Testing only the unauthenticated path (401, correct) and the happy
path (needs credentials nobody had) would have found nothing.

## Two API-checking mistakes to avoid on solviony.com

- **Always send `Accept` and `Content-Type`.** A header-less `curl -X POST`
  trips the WAF and returns 403, or hangs. That is what produced the false
  claim that `/api/ai/chat` "hangs for 45 seconds" — with real headers it
  returned 404 in 0.4s. `docs/integration-guide.md` already recorded this for
  the Labs purchase endpoint; it applies to every endpoint on this host.
- **Allow 60-90 seconds, not 30.** This origin is erratic: an error page took
  14.9s, a product page 50.2s, `apt` fetched 4.7 kB in 46s. A short cap
  reports a working service as HTTP 000, which is indistinguishable from an
  outage. A 15s probe in `packaging/build-packages.sh` declared the live apt
  repository dead and shipped a disabled source because of exactly this.

---

## Solvy's "Service not running" was a keyring deadlock (found 2026-09-15)

Survived three ISO builds because **the files on disk were correct**. The
fault existed only at runtime, and only on a machine whose login keyring had
never been initialised. Every inspection of the mounted image found nothing,
correctly.

Found in two minutes once there was SSH into a running install, with
`faulthandler.register(signal.SIGUSR1)` and a stack dump:

```
do_POST -> refresh_providers -> Session.token()
  -> keyring_store._collection -> secretstorage.get_default_collection
  -> create_collection -> exec_prompt -> select()      [forever]
```

`secretstorage.get_default_collection()` **creates** the collection when it
does not exist, and creating one raises a D-Bus **prompt** — a dialog for a
human to click. A background service never shows one, so it waited forever.
`http.server` is **single-threaded**, so that one prompt wedged every request
the service would ever receive. The service was healthy throughout: socket
bound, "Service ready" logged, `is_running()` returning True. Only the replies
never came.

Two fixes, both needed:

- `solviony_id/keyring_store.py` — read paths use `get_any_collection()`,
  which returns an existing collection or raises and **never creates**.
  `collection.unlock()` is skipped on the read path because that is a prompt
  too. Only `save()`, reached solely from an interactive sign-in, may create.
- `solviony-ai/ai_service.py` — the provider probe runs on a background thread
  behind a non-blocking lock; handlers read a cached answer. No request can
  wait on the Secret Service regardless of how slow it gets.

**Never call into libsecret from a request handler, a constructor, or
anything a service's startup path waits on.**

## The lock screen is not GDM

The login screen is GDM's own gnome-shell (session mode `gdm`, reading
`/etc/dconf/db/gdm.d/`). The **lock** screen is the logged-in user's shell in
mode `unlock-dialog`, reading the **user session's** `enabled-extensions`.

With `solvionyx-greeter` enabled only in the GDM profile, the lock screen got
the Aurora theme (user-theme is in both lists) and none of the branding. It is
now in both. It cannot leak onto the desktop: its metadata declares
`"session-modes": ["gdm", "unlock-dialog"]` and `user` is absent, so
gnome-shell reports `State: INITIALIZED` on the desktop and enables it only
when the screen locks.

## libadwaita: cannot be themed, CAN be recoloured

Verified on a running install — `gtk-theme` was `Solvionyx-Aurora` and
Nautilus, Settings, Software, Text Editor and Calculator were all still stock.
That is the whole of "the theme did not reach everywhere". Nothing was
misconfigured.

libadwaita draws from NAMED COLOURS and loads the user stylesheet after its
own, so redefining `window_bg_color`, `accent_bg_color`, `headerbar_bg_color`
and friends restyles the application. `branding/gtk-theme/gtk-4.0/gtk.css`
does exactly that.

It buys **colour, not layout**. Rounded corners, spacing and widget shapes
stay as libadwaita draws them. Matching a concept mockup means writing the
application — which is why `solviony-store/` and `solvionyx-files/` exist.

Installed **per user**: GTK 4 reads only `$XDG_CONFIG_HOME/gtk-4.0/gtk.css`
and honours no system-wide equivalent. `/etc/skel` covers future accounts;
`solvionyx-theme`'s postinst seeds existing homes and never overwrites a file
already there.

## Two new applications

- `solviony-store/` — App Store. AppStream for the catalogue, PackageKit for
  installs (which raises its own polkit prompt, so the store never runs as
  root). Backend runs as a SUBPROCESS: PackageKitGlib dispatches async
  completions onto the GLib context that owned its D-Bus connection, and
  in-process from a GUI it never returns.
- `solvionyx-files/` — file manager. Gio for everything. **`trash()` only,
  never `delete()`** — the build fails if `.delete(` appears — and no
  privilege escalation, also gated. Directory listing runs on a worker thread
  with a generation token so a slow earlier listing cannot overwrite a newer
  one.

## Checks must match calls, not words

Two build gates written this session flagged their own source comments:

- a `\bsudo\b` grep matched the store backend's docstring "Never sudo and
  never a shell";
- a `https://...solviony.com` link checker matched dead URLs quoted in
  comments documenting why they were replaced.

Both would have failed the build on correct code — the same way the extension
linter once did. Match a **quoted argv entry** (`"sudo"`) rather than a bare
word, and write documentation URLs without the scheme.

## A sign-in that succeeds and is forgotten (found 2026-09-15)

Three device-flow sign-ins. Three access tokens issued by the server, none
revoked. `solviony-id status` reported not signed in every time, and Solvy
reported `configured: False`. Nothing logged an error, because from every
component's point of view nothing failed.

**The Secret Service always offers a collection at
`/org/freedesktop/secrets/collection/session`, and it is not a keyring.** It
is in-memory scratch space for the lifetime of the daemon. It is unlocked,
it accepts writes, it reads back correctly, and it is discarded at logout.

`secretstorage.get_any_collection()` tries the default alias, then the
session collection, then the first of `get_all_collections()`. On a machine
whose on-disk keyring failed to unlock, **the session collection is the only
candidate**, so the "never prompt, never create" read path that fixed the
earlier deadlock landed straight on ephemeral storage and called it success.

Why the keyring failed to unlock, on this install specifically:

```
gnome-keyring-daemon: couldn't initialize slot with master password:
                      The password or PIN is incorrect
```

`login.keyring` was created 18:46. `/etc/shadow` was rewritten at 19:43,
while `/etc/shadow-` still carried the 18:05 install-time content. The
account password was changed an hour after the keyring was keyed to the old
one, by a route that bypassed PAM — `usermod`, `chpasswd` and direct
`/etc/shadow` edits all do — and nothing re-keys the keyring afterwards.
**This is not shipped**: `/etc/skel` contains no keyrings, and a normal
install keys the keyring to the installer-set password on first login.

Fixes, in `solviony_id/`:

- `keyring_store._is_ephemeral()` identifies the session collection by
  object path. `save()` refuses it outright rather than writing a token that
  evaporates.
- `save()` reads back through the ordinary `load()` path afterwards. **A
  write the read path cannot find is a failed write**, whatever the daemon
  reported.
- `_durable_collections()` probes `aliases/default` and `collection/login`
  by path instead of trusting `get_all_collections()`, which raised
  `ItemNotFoundException` outright here — one unopenable entry in the
  service's `Collections` property loses the whole enumeration.
- `can_store()` and `status()`'s new `durable_storage` field answer the
  question `secure_storage` never did: not "can I read the keyring" but
  "will a write survive logout".
- `complete_login()` returns `error="storage"`, not `"error"`. The sign-in
  genuinely succeeded; only remembering it failed, and both sign-in UIs now
  say so and name the fix.
- **`solviony-id doctor`** prints the collection table, the verdict and the
  repair. `--repair` renames an unusable `login.keyring` aside — never
  deletes it — so PAM creates a fresh one at next login.

Five regression tests in `test_device_flow.py`; three of them fail against a
reconstructed pre-fix control.

**The general rule: storage that accepts a write is not storage that kept
it.** Anything holding a credential across a reboot has to prove durability,
not availability.

### Renaming a keyring under a live daemon does nothing (2026-09-15, same day)

The first `--repair` appeared to work — it renamed `login.keyring` to
`login.keyring.unusable-*` and reported success — and changed nothing.
gnome-keyring-daemon still held that keyring in memory and wrote it straight
back, producing a **new** `login.keyring` within the same second, keyed to
the same password nobody has. The D-Bus service still listed
`/org/freedesktop/secrets/collection/login`, still unopenable.

`repair()` now refuses while `$XDG_RUNTIME_DIR/keyring/control` exists, and
re-checks after the rename in case a daemon went undetected. It offers the
two routes that actually work: change the Login keyring's password in
seahorse using the **old** password (keeps everything), or run the repair
from a text console with the desktop logged out.

**The daemon's liveness marker is its control socket, not `pgrep`.** On this
install `ps` showed no command at all for the process that owned
`org.freedesktop.secrets`.

## St's `width` is the CONTENT box (found 2026-09-15)

The fourth desktop tile hung outside the greeting panel's scrim in every
screenshot. The stylesheet looked correct and its own comment said so:

    /* Four equal tiles plus the 12px gaps fit the 522px column exactly. */
    width: 114px;

They do not. **St adds padding and border on top of a declared `width`**,
the opposite of the `box-sizing: border-box` habit. A tile declared 114px
with `padding: 14px` and `border: 1px` occupies **144px**, so four of them
plus three 12px gaps need 612px inside a 522px column — 90px of overflow.
St clips nothing and logs nothing. The only symptom is the screenshot.

Confirmed rather than assumed: the VM runs 1280x800, and measuring the
panel and the clock card against a screenshot of it gives a consistent
scale only under the content-box reading (~1.56, matching 2000/1280) and an
inconsistent one under border-box.

Correct arithmetic, and what now ships: column content 500px; ask bar
`470 + 28 + 2 = 500`; tiles `4 x (86 + 28 + 2) + 3 x 12 = 500`. Tile text
was measured with Pango on the real session at the real font — the widest
subtitle, "Get things done", is 76px in Cantarell 11px, so 86px leaves 10px
before anything wraps.

**`build/check_st_box_widths.py`** does this arithmetic at build time and
`pkg_solvionyx_shell` fails on it. It earned its place immediately: the
first attempt at the fix used 88px, remembered the padding, forgot the
border, and overflowed by 8px. The gate caught it before it shipped.

Two things that made the checker itself wrong at first, both worth knowing
for any regex over these stylesheets:

- **A selector is declared more than once here** — the original rule, then a
  later revision with a dated comment. Reading only the first match found no
  `width` at all and passed silently.
- **`re.MULTILINE` is not optional.** Anchoring on `(?:^|;)` without it means
  `^` is the start of the whole block, so every declaration that follows a
  comment is invisible — which, in a stylesheet this heavily annotated, is
  most of them.

## Two keyring daemons race, and PAM does not always win (found 2026-09-15)

After the stale keyring was cleared and PAM created a fresh one, storage
still would not persist. The journal, filtered to the login in question:

```
23:03:30  gnome-keyring-daemon[41184]   (socket-activated, no password)
23:03:45  gkr-pam: unlocked login keyring
23:03:46  gnome-keyring-daemon[41784]: another secret service is running
```

Zero `master password` errors — the keyring was fine. **The daemon holding
the unlocked keyring was not the daemon serving D-Bus.** `41184` owned
`org.freedesktop.secrets`, having started fifteen seconds before login, and
PAM's daemon backed off.

Debian starts gnome-keyring **two ways at once**: `pam_gnome_keyring.so`
(auth, plus `session ... auto_start` in `/etc/pam.d/gdm-password`) and the
systemd user units, enabled through `/etc/systemd/user/sockets.target.wants/`
and `graphical-session-pre.target.wants/`. **Only PAM has the login
password.** A systemd-started daemon can never unlock anything. Whichever
claims the bus name first wins, and `gnome-keyring-daemon.socket` is
`WantedBy=sockets.target`, so it fires as soon as the user's systemd manager
exists — which an SSH or console session is enough to cause.

The consequence is precisely the symptom this file already documents one
section above: no `login` collection, the `default` alias pointing at a
locked keyring, and every write landing in the in-memory `session`
collection. **The same visible failure, a completely different cause** —
which is why the first diagnosis (a password changed outside PAM) was
correct about this machine and still did not fix it.

`solvionyx-defaults`' postinst now masks both units (`ln -sf /dev/null
/etc/systemd/user/<unit>`, what `systemctl --global mask` writes), and its
postrm removes the mask — but only when the path is still a symlink to
/dev/null, never an administrator's own file. Safe because both units are
`WantedBy` only; nothing is `RequiredBy` them, so `graphical-session-pre`
does not fail without them.

`solviony-id doctor` reports `keyring units masked` and checks it **before**
the stale-password case, because masking loses nothing and renaming a
keyring does.

### Never prompt past a keyring that is already open (2026-09-15)

With the daemon race fixed, `doctor` reported the healthy state plus one
leftover: `default present, locked`, `login present, unlocked`. A stale
locked keyring sat on the default alias with the real, working one behind it.

`_collection(create=True)` walked the list and unlocked as it went, so it
would have hit the locked keyring first and raised an unlock **prompt** —
for a keyring nobody needed and nobody had the password for — before ever
reaching the unlocked one. Now it makes two passes: take any already-unlocked
durable collection first; only then consider unlocking one. Pinned by a test
that fails against the interleaved order.

**Ordering a list of candidates by preference is not the same as ordering the
expensive operations you perform on them.** The cheap, silent check belongs
in its own pass.

## "Takes forever requesting a sign in code" (found 2026-09-15)

Measured, not guessed. Three consecutive real `request_device_code()` calls
from the VM:

```
run 1: 35.83s      run 2: 4.75s      run 3: 0.80s
```

and curl of the same endpoint peaked at **44.14s**, with DNS at 4ms, TCP
connect 50ms and TLS 110ms on every one. **It is solviony.com's PHP-FPM cold
start, not the network.** The origin goes cold again within minutes, so the
first sign-in attempt any real user makes is the slow one.

Two client-side defects that turned a slow server into a broken feature:

- **`DEVICE_CODE_TIMEOUT_SECONDS` was 45, against a measured 44.14s.** Not a
  timeout — a coin toss, and losing it fails the whole sign-in with "Could
  not reach Solviony ID" on a server that was about to answer. Now 90, the
  top of the 60-90s range this file already prescribes for this origin. The
  old comment claiming "0.4 to 9.1 seconds" was measured on a warm origin
  and was wrong about the only case that matters.
- **`qt_widgets` called `begin_login()` ON THE GUI THREAD.** The first-boot
  wizard froze solid for 36-44 seconds: no repaint, no way to tell a slow
  server from a hung application. Now a `_CodeWorker(QThread)`, the same
  shape as the `_LoginWorker` that was already there for polling.

Both UIs now show `device_flow.SLOW_REQUEST_HINT` after 8 seconds, so a long
wait reads as progress. Verified headless with `begin_login()` forced to
sleep:

```
  1.0s  Requesting a sign-in code...
  8.8s  Still waiting for Solviony ID. The first request after a quiet...
 46.8s  CODE: DCCWLFDN
   187 event loop ticks during the wait  (0 = frozen GUI)
```

**A QTimer cannot warn you about a blocked event loop.** The hint and the
worker thread are one fix, not two: the timer that explains the wait can
only fire if the wait is not happening on the GUI thread.

The real fix is on the server — keep PHP-FPM warm / preload opcache on
solviony.com — but that is out of this repo's scope (Hard Rule 5) and the
client had to stop failing regardless.

## Solvy sent the wrong token to Cloud (found 2026-09-15)

`query_solviony()` authenticated with `Session().token()`. That is the
**Solviony ID** OAuth token from solviony.com. `cloud.solviony.com` runs its
own Sanctum guard and 401s it. The two are not interchangeable and do not
even look alike:

```
id token  : eyJ0eXAiOiJK...   JWT, solviony.com
cloud tok : 13|vs06MwlpW...   Sanctum, cloud.solviony.com
```

Every Solvy message failed in ~0.4s and was reported as *"Solvy's cloud
service could not be reached. It may not be available in your region yet, or
you may be offline."* — confident, specific, and about none of the actual
problem. The endpoint was fine throughout: the same account, the same
moment, with the Cloud token returns 200 and `claude-sonnet-5` in 1.96s.

`Session` now has two clearly separated accessors: `cloud_token()` (pure
read, safe for Solvy's provider probe, which must never block) and
`ensure_cloud_token()` (exchanges via `/api/auth/device-token` and persists,
for paths where a network call is already expected). The second exists
because `complete_login()` treats the Cloud exchange as best-effort — so a
properly signed-in user can legitimately have no Cloud token and, before
this, no way to get one short of signing out and back in.

**`build/check_cloud_credential.py` gates it, and it is an AST check, not a
grep.** `_solviony_available()` in the same file calls `Session().token()`
correctly, to ask whether anyone is signed in. A word-match would fail the
build on correct code — the third time this repo has nearly done that.

## Solviony Cloud: the Drive API was website-only (2026-09-15)

Cloud has 42 API routes; **five accepted a token.** Everything else —
`/api/drive/*`, `/api/files/*`, `/api/folders/*`, `/api/uploads/*`,
`/api/mail/*`, `/api/shares*`, `/api/workspaces*`, `/api/notifications*` — is
declared in `routes/web.php` under the `web` middleware and the SESSION
guard, for the Cloud website's own JavaScript. Its own comment says so:
`// Drive SPA API (session-authenticated)`. A bearer token got 401 from every
one, while `/api/user` returned 200 in the same script seconds earlier.

So Cloud integration was not unfinished — the API the OS needed did not
exist. `docs/server-fixes/cloud-drive-api/` adds a token-authenticated
`/api/v1/` namespace inside the `auth:sanctum` group, reusing the controllers
unchanged (verified: zero `session(`/`Session::`/`cookie(` across
DriveController, FileController, FolderController; `resolveWorkspace()` reads
only query params and re-checks membership itself).

**A new prefix, not the existing URIs.** Laravel matches the first registered
route and `api.php` loads before `web.php`, so re-registering
`/api/drive/listing` under Sanctum would have made the *website's* own
cookie-authenticated requests 401. That would break Cloud to fix the OS.

New on the OS side:

- **`solviony_cloud/`** — stdlib client, 12 tests. Every field list in its
  docstring was READ OFF A REAL 200, not inferred; `solviony-store`'s
  `labs_client.py` still carries a warning about the alternative.
- **`solviony-cloud`** CLI — `ls`, `search`, `get`, `whoami`, so "is it the
  app or the API" never needs a desktop session to answer.
- **Solviony Cloud in `solvionyx-files`**, via a private `solviony-cloud://`
  scheme rather than a gvfs backend (which is a compiled GIO module against a
  versioned ABI — the same wall that ruled out a gnome-software plugin).

Two traps this API sets:

- **`files` is a Laravel paginator, not a list.** `{"data": [...],
  "next_page_url": ...}`. Iterating it yields the paginator's own keys.
  `list_folder()` follows the pages so no caller sees them.
- **Folders navigate by INTEGER `id`, items are addressed by `uuid`.** The
  server does `Folder::find($folderId)`, a primary-key lookup, so passing a
  uuid silently returns the ROOT listing rather than failing. `Entry` carries
  both for that reason.

Files opened from the Cloud are downloaded to `~/.cache/solvionyx-files/cloud`
and are **copies** — the status bar says so, because silently discarding
someone's edits would be far worse than not offering to save them. Upload,
write-back and sync are not built yet.

## Cloud upload, write-back, and what "sync" honestly is (2026-09-16)

**Upload.** `POST /api/v1/uploads/chunk` takes a real multipart file, so the
stdlib client hand-rolls the encoder. **Chunk size is bounded by PHP, not
nginx**: nginx allows 128 MB, PHP allows `upload_max_filesize=2M`, so a 4 MB
chunk fails no matter what nginx says. 1 MiB chunks, inside the endpoint's
own `total_chunks max:10000`. Verified: 2.5 MiB in 3 chunks, correct size
server-side.

**Write-back needed a server change first.** `finalize()` ended in an
unconditional `File::create()` — no same-name check — so saving an edited
copy would have added a duplicate on every save, forever. The `files` table
already had `version` and `previous_version_id`; the upload path just never
wrote them. `docs/server-fixes/cloud-file-versions/` adds an optional
`replaces_file_id` **in the controller, not the service** (the service is the
website's uploader; leaving it alone means the website cannot regress), in
one transaction: version chain recorded, folder rollup and quota corrected,
predecessor soft-deleted to the Drive trash. Verified live — one copy before,
one copy after, `version: 2`, `previous_version_id: 14`.

In Files, opened cloud files are watched with a `Gio.FileMonitor` on
**CHANGES_DONE_HINT, not CHANGED** — editors write in bursts and CHANGED
would push several versions per save. The monitor is held in a module-level
dict because GIO stops delivering the signal once the object is collected,
and write-back that silently stops working is worse than none. One upload in
flight per file, and the watch re-arms on the NEW uuid after each save, or
the second save would try to replace a trashed row.

**`trash()`, not `delete()`, on the client.** It is what the call does (soft
delete), and `builder_v6_ultra.sh` greps the installed Files app for
`.delete(` and fails the build. A truthful name keeps that gate meaningful
rather than forcing an exception to it.

**Sync is a change feed, not a sync protocol.** `POST /api/sync/delta`
returns files and folders whose `updated_at >= since`, scoped to the calling
user. **It reports no deletions at all** — a trashed file simply stops
appearing — so it can drive "refresh what changed" and cannot by itself drive
a local mirror that has to delete anything. Anything claiming two-way file
sync needs conflict handling and a deletion feed that do not exist yet.

## Online Accounts, for real this time (2026-09-16)

GNOME's Online Accounts panel **cannot list Solviony Cloud**, and packaging
cannot change that: `libgoa-backend-1.0.so` compiles its provider list in
(this image: exchange, fedora, imap_smtp, kerberos, owncloud, windows_live —
read out of the library with `strings`) and ships no plugin, config or
drop-in directory. Checked on a running install rather than assumed, twice.

So the Solvionyx Control Center's "Solviony Account" group is now **"Online
Accounts"**, with a real provider row — icon, name, subtitle, status,
Connect / Sign out — and a `solvionyx-online-accounts.desktop` launcher named
"Online Accounts" so it is reachable where people look for it.

**`QIcon.fromTheme()` is not reliable enough to ship an icon on.** It
returned a null icon for an icon that was installed and present: Qt resolves
the XDG theme through its platform theme plugin, and when that is not active
the lookup fails silently and the label renders blank. `provider_pixmap()`
reads the known install path first and only falls back to the theme.

## The image had no clock (found 2026-09-16)

```
E: Release file for http://deb.debian.org/debian/dists/bookworm-updates/InRelease
   is not valid yet (invalid for another 8h 46min 22s).
```

Every repository failed, **Debian's own included**, which is the tell: this
was never a problem with the Solvionyx repo. apt refuses a Release file dated
in the future, and the machine's clock had fallen behind every one of them.

Measured on the install:

```
System clock : 2026-09-16 05:25:04 UTC
RTC time     : 2026-09-16 14:42:21 UTC     <- correct
System clock synchronized: no
NTP service: n/a
```

The hardware clock was right and the system clock was **9h17m behind** —
the classic result of a VM surviving a host suspend. What made it permanent
rather than self-correcting:

**No NTP client was installed at all.** Not `systemd-timesyncd`, not
`chrony`, not `ntp` — `/lib/systemd/systemd-timesyncd` did not exist.
**Debian 12 does not install systemd-timesyncd by default** (it is split out
of `systemd` into its own package) and nothing in this image ever pulled it
in. So every Solvionyx machine has been running a free-running clock.

apt is the loud symptom. The quiet ones are worse: TLS certificate validity
windows, OAuth/JWT `exp` and `iat`, Sanctum expiry, and the device flow's own
`expires_in` all fail against a clock that is hours out, and none of them say
"your clock is wrong".

Fixed in two places, because they cover different machines:
`build/config/package-lists/base.list` for new ISOs, and a
`systemd-timesyncd | chrony | ntp` dependency on `solvionyx-defaults` for
machines already installed. Its postinst runs `timedatectl set-ntp true` —
installing a time daemon without starting it would leave the clock exactly as
wrong as before. The alternation is the right shape because all three
`Provides: time-daemon` and `Conflicts: time-daemon`, so any one satisfies it
and two can never be installed together.

**Recovery on a machine already skewed is not `apt`** — apt is the thing that
is broken. The RTC is usually still correct, so:

```bash
sudo hwclock --hctosys      # pull the correct time from the hardware clock
sudo apt update             # now the Release files validate
```

**A Release file "not valid yet" for EVERY repository is a clock symptom, not
a repository symptom.** Check `timedatectl` before touching sources.list.

## dpkg replaces files; it does not replace running user services (2026-09-16)

After an upgrade that installed the Cloud-token fix, Solvy still answered
"Solvy's cloud service could not be reached". The installed file was correct:

```
/opt/solvionyx-ai/ai_service.py:309   token = Session().ensure_cloud_token()
solvionyx-ai 2026.09.16.2
```

The **running process** was 16 minutes older than the upgrade and still held
the pre-fix code. `systemctl --user restart solvionyx-ai.service`, and the
same query returned `{"status": "success", "provider": "solviony",
"response": "READY"}`.

**A per-user systemd unit keeps its old code in memory until that user logs
out.** dpkg swaps the files and stops there. So a fix can be released,
installed, verified on disk, and still be absent from the running system —
and every check short of restarting the service agrees that it shipped.

`solvionyx-ai` and `solviony-id` postinsts now walk `/run/user/*`, skip uids
below 1000, and for each one:

```sh
runuser -u "$_user" -- env XDG_RUNTIME_DIR="$_rt" systemctl --user daemon-reload
runuser -u "$_user" -- env XDG_RUNTIME_DIR="$_rt" systemctl --user try-restart <unit>
```

`systemctl --user` as root does not reach another user's manager, hence the
runtime-directory route. **`try-restart`, not `restart`**: a user who is not
running Solvy should not have it started for them by an upgrade. `runuser` is
in `util-linux`, which is Essential, so it is always present.

**When a fix "did not work" after an upgrade, check the process start time
before re-reading the code.** `ps -o lstart= -p "$(systemctl --user show -p
MainPID --value <unit>)"` against the dpkg install time answers it in one
line.

## install_file() shreds binaries (found 2026-09-16)

The Solviony Cloud icon was installed, the right size, owned by root, at the
correct path — and rendered blank. `QPixmap` returned null; `QImageReader`
said "Unsupported image format" for a file `supportedImageFormats()` listed
`png` for.

```
shipped : 89 50 4e 47 0a 1a 0a 00      <- 0d missing
correct : 89 50 4e 47 0d 0a 1a 0a
```

`install_file()` in `packaging/build-packages.sh` copies with
`tr -d '\r'`. Correct for scripts, catastrophic for everything else: a PNG's
signature contains a literal CR, and removing it leaves a file no decoder
accepts. `install_binary()` already existed for this, and the parallel
`solviony-id` icon loop already used it — one call site used the wrong one.

**Nothing detects this by looking.** `ls` shows a plausible name and size,
dpkg ships it, the file is present on the installed system, and the only
symptom is an icon that does not draw.

`verify_binaries()` now runs in `emit_package()` and checks every staged
`*.png`/`*.jpg`/`*.jpeg` by magic bytes.

**And the first version of that gate was wrong in this repo's favourite way.**
It compared each file against the format its *extension* claimed, and
immediately failed the build on `branding/wallpapers/aurora-bg.jpg` — which
is a perfectly good **PNG that is merely misnamed `.jpg`**, installed
correctly with `install_binary`, and rendering fine for months because
GdkPixbuf sniffs content and ignores names. The gate now asks "is this a
readable image at all", which is the actual property at stake: CR-stripping
destroys every format's signature, so matching any known one is the real
test. Verified both ways — valid images pass, a re-introduced `install_file`
is caught with its bytes printed.

**Debugging note: `supportedImageFormats()` listing a format tells you
nothing about a specific file.** `QImageReader(path).canRead()` and
`errorString()` are what separate "Qt cannot do PNG" from "this PNG is not a
PNG".

## Solvy could not act, because the prompt said it could not (2026-09-16)

Asked to open a website, Solvy answered: *"I can't browse the web or navigate
to sites myself — I run locally on your machine without internet access."*
The model was not being unhelpful. It was reading its own system prompt:

> "You run locally as a background service on the user's own machine."

No capabilities were described, so it described having none. **When an
assistant refuses something it can do, suspect the prompt before the model.**

Three pieces now exist:

- **`solviony-ai/actions.py`** — the allowlist. The model chooses a NAME from
  a fixed table and supplies arguments; this module decides what that name
  means and builds the argv. No shell anywhere: every call passes a list, and
  `shell=True` appears only in prose (checked by AST, not grep — the phrase
  occurs twice in the docstrings explaining its absence).
- **`solviony-ai/desktop_context.py`** — what machine this is: OS, kernel,
  uptime, battery, local time, and the installed application names, so
  `launch_app` can only be offered things that exist. Cached 5 minutes, no
  network, no D-Bus — it runs on the request path of a single-threaded
  service, where a 30-second probe and a keyring deadlock have already been
  learned the hard way.
- **`_finish()`** in `ai_service.py` — one place that turns a reply into a
  result, so all three providers get actions without the logic existing three
  times. The raw JSON directive never reaches the chat window **or the
  history**: a model that sees its own protocol echoed back starts answering
  everything in JSON.

Verified against the live model: *"Can you go to solviony.com"* →
`open_url ok=True`; *"What OS am I running and how much memory is used?"* →
`system_info` with real figures; *"How do I change the volume in Linux?"* →
no action, just an answer; *"Open the folder /etc"* → refused, "only folders
inside your home directory".

**Two real bugs the tests caught before shipping.** The directive regex
`\{[^{}]*"solvy_action"[^{}]*\}` cannot match a directive, because every real
one contains a nested `"args": {...}` — it matched nothing and **every action
would have silently become ordinary chat**, looking exactly like a model that
would not cooperate. And `open_url` tested for `"://"` to spot a bare domain,
so `javascript:alert(1)` was rewritten to `https://javascript:alert(1)`,
which urlparse reads as scheme `https` with a netloc — and sailed through the
scheme check. Both now have tests that fail against the old code.

## The wake word was never "Hey Solvy" (2026-09-16)

`DEFAULT_MODEL_NAME = "hey_jarvis"`. openWakeWord detects only the phrases it
ships pretrained models for — alexa, hey_jarvis, hey_mycroft, timer, weather
— and there is no "Hey Solvy" without running its synthetic training
pipeline. The assistant listened for "Hey Jarvis" while the whole product
said "Hey Solvy".

**And it was not listening at all.** `solvy-voice-agent.service` had failed
**385 times** in a restart loop on `ModuleNotFoundError: No module named
'pyttsx3'` — a missing *speech output* package killing the process at import,
so the microphone never opened. The symptom ("saying Hey Solvy does nothing")
points at audio; the cause was text-to-speech.

- `tts_engine.py` now treats speech as **optional by construction**. A voice
  assistant that cannot speak is degraded; one that cannot listen is broken.
  `speak()` returns False and the agent falls back to a notification.
- `solvy_wakeword.py` replaces openWakeWord with **vosk under a restricted
  grammar** — already installed, model already on disk, fully local, and it
  recognises the actual phrase.

**vosk's lexicon does not contain "solvy".** It is a coined name, so the
grammar silently *drops* it (`Ignoring word missing in vocabulary: 'solvy'`)
and can never match. A free decode of real speech shows what the acoustic
model actually hears: "hey solvy" → **"hey salvi"**, "solvy" → "solving".
The grammar is therefore built from in-vocabulary near-homophones — salvi,
solvay, sol vi — which is why it works. `[unk]` must stay in the grammar:
without it the decoder is forced to emit a wake phrase for *any* audio.

Measured with real synthesised speech plus trailing silence (live capture
always has silence after the phrase; a file that simply ends does not, and
that alone made bare "solvy" look like a failure):

```
hey solvy               -> WOKE at 0.56s
solvy                   -> WOKE at 0.56s
what time is it         -> no wake
open the browser please -> no wake
30s of silence          -> 0 wakes
```

**The voice agent now ships through apt.** Its sources were installed only by
`builder_v6_ultra.sh`, so a one-line fix could not reach an installed machine
— reinstalling the OS was the sole delivery mechanism, which is precisely the
problem the packaging system exists to end. The venv and the 68 MB speech
model stay with the ISO; they are large and change almost never.

## The microphone is not reaching the guest (found 2026-09-16)

The voice agent runs, loads the vosk grammar, and logs
`Voice agent listening for wake phrase ('Hey Solvy')`. It still cannot hear
anything, and the reason is below the software entirely:

```
$ arecord -D default -d 2 -f S16_LE -r 16000 -c 1 /tmp/mic.wav
Recording WAVE '/tmp/mic.wav' : Signed 16 bit Little Endian, Rate 16000 Hz, Mono
  bytes: 44                      <- a WAV header and ZERO samples
  arecord: pcm_read: read error: Interrupted system call
```

The ALSA capture device exists (`card 0: Intel [HDA Intel] ... Generic
Analog`) and opens cleanly, then delivers no samples and blocks until killed.
That is a host-side passthrough problem — in UTM, the VM needs an input
device enabled and macOS must have granted UTM microphone permission. No
amount of work in the guest changes it.

**Audio OUTPUT works on the same card**: espeak-ng rendered 28,377 samples at
peak 20,700 and `aplay` played them. Input and output are separate paths
here; do not infer one from the other.

**Diagnosing a "wake word does nothing" report starts with `arecord`, not
with the wake engine.** A 44-byte capture answers it in one command, and the
byte count is the tell — the header is always written, the samples are not.

## Solvy answers out loud now (2026-09-16)

A wake word with no acknowledgement is indistinguishable from a wake word
that is not working — which is exactly how this felt while it was listening
for the wrong phrase. `voice/feedback.py` adds what every assistant people
already use does:

- a rising two-note chime the instant the wake phrase is detected, played
  **before** anything slow;
- a short tone while the reply is being fetched, because a cold
  solviony.com round trip is seconds long and silence reads as failure;
- a falling pair when listening stops.

The tones are **synthesised, not shipped as audio files** — a few lines of
numpy, so there is no asset to go missing, no sample-rate mismatch with the
device, and nothing to package. Rendered once into `$XDG_RUNTIME_DIR/solvy/`
and replayed. Playback is `Popen`, never `run`: the chime must not delay the
microphone reopening, and a machine with no sink degrades to silence rather
than blocking the wake loop.

Speech itself now works end to end (`espeak-ng` is a dependency of
`solvionyx-ai`, `pyttsx3` is installed into the voice venv by the postinst):
`TTSEngine.available()` → True, `speak()` → True, verified on the machine.

**Ordering bug worth remembering:** the first version of that postinst
restarted the voice agent and *then* installed pyttsx3, so the freshly
restarted agent logged `speech output unavailable: No module named 'pyttsx3'`
seconds after the package that fixes it was configured. Install
dependencies before restarting what needs them.

## Milestone 4: Solviony Labs in the App Store (2026-09-16)

### The Labs client was written against guesses, and two were wrong

`labs_client.py` said so itself: its field names were "the best available
guess, not a verified contract... recheck against a real authenticated
response before relying on this in anger." Rechecked with a real signed-in
account:

| Endpoint | Assumed | Actually |
|---|---|---|
| `GET /api/labs/apps` | a list | a **Laravel paginator** (`data`, `next_page_url`) |
| `GET /api/labs/user/entitlements` | `{"entitled_app_ids": [...]}` | a **bare array** |
| `GET /api/labs/apps/{id}/download` | `{"download_url": ...}` | correct, **plus `package_format`** |
| route key | id or slug | **integer id only** — a slug 404s |

The entitlements one could never have worked: the old code called
`body.get(...)` on what the server returns as a list, which raises
`AttributeError`. It passed its tests because the tests mocked the imagined
shape.

Apps use `title` and `tagline`, not `name`/`summary`. `TIMEOUT_SECONDS` was
20 against an origin whose cold start is measured at 44s — raised to 90.

Purchase is the one field still unverified and is now the only thing in that
file labelled a guess: this account owns nothing and the only published app
is free, so no Stripe Checkout response has ever been seen.

### `package_format` is a hint, not a promise

The one published Labs app reports `package_format: "deb"` and a
`download_url` of `https://solvionyhub.com` — a **website**. So
`labs_panel.acquire()` checks what it actually received: a URL with no
filename, or bytes that do not begin `!<arch>\ndebian`, are opened in a
browser instead of handed to a package manager. Feeding a web page to dpkg
is the failure this prevents.

Installs go through `pkcon install-local`, so PackageKit still does the
privileged step behind polkit and the store never runs as root.

### The import that would have failed on every installed machine

`solvionyx-store.py` installs to `/usr/share/solvionyx/store/` while its
library modules install to `/usr/lib/solvionyx/solviony-store/`. Python puts
only the script's own directory on `sys.path`, so `import labs_panel` works
perfectly from a source checkout and raises `ImportError` on every real
install. `store_backend.py` never exposed this because it is invoked as a
**subprocess by absolute path**, not imported. The store now appends the
library directory explicitly.

**A split between `/usr/share` (the app) and `/usr/lib` (its modules) is
invisible until something is imported rather than executed.**

### The publish pipeline, and what it actually gates on (2026-09-16)

`LabsApiController@index` returns only:

```php
->where('status', 'approved')
->where('visibility', 'public')
->whereNotNull('published_at')
```

So a developer's app reaches the App Store **automatically** once it is
approved and published — there is no second switch on the OS side, and
nothing in the client decides what is visible. The only app currently
listed is a test submission sitting in that state.

Three endpoints existed that nothing was using:

- `GET /api/labs/apps/{id}` — the detail a listing needs. The catalogue
  summary carries **no description, developer or screenshots**; those exist
  only here, which is why the store now makes a second request for the app
  page rather than reusing the list row.
- `GET /api/labs/apps/{id}/updates` — Labs apps are in no apt repository, so
  PackageKit will never report an update for one. This is the only way an
  installed Labs app can learn a newer version exists.
- `POST /api/labs/apps/{id}/install-event` — so a developer's
  `download_count` is real. Best-effort and swallowed: telemetry must never
  make an install the user already completed look failed.

`index` also honours `search` and `category` in SQL, so both are passed
server-side now. A client-side filter can only ever search the page it has.

**The update check was silently wrong, and looked right.** The controller
reads `query('installed_version', '0.0.0')`; the client sent `version`. So
the server compared against 0.0.0 every time and always answered
`has_update: true` — a permanent, un-clearable update badge on every
installed Labs app, from an endpoint returning a perfectly plausible 200.
Now verified: `0.9.0 → true`, `1.0.0 → false`, `1.1.0 → false`, with a test
pinning the parameter name.

Icons are fetched once into `~/.cache/solvionyx-store/labs-icons/` and read
locally after; a failed or oversized icon returns None and the card falls
back to a generic one rather than stalling the page it decorates.

## "It becomes unresponsive when idle" was a policy, not a fault (2026-09-16)

```
sleep-inactive-ac-type    = 'suspend'
sleep-inactive-ac-timeout = 1200
```

GNOME's stock default suspends an idle machine after twenty minutes **on AC
power**. That is a laptop-on-battery default applied to everything. On this
OS it produced a desktop that "becomes unresponsive when you don't do
anything for a while": it had suspended, and a suspended guest does not
reliably resume.

It is also the most likely origin of the 9-hour clock skew that broke apt
against **every** repository, Debian's included — a VM's clock does not
survive suspend, and until `systemd-timesyncd` shipped nothing was correcting
it. Two symptoms, one cause, found weeks apart.

`01-solvionyx-ux.gschema.override` now sets
`sleep-inactive-ac-type='nothing'`. **Battery behaviour is deliberately
untouched** — suspending a real laptop that is running out of power is
correct. The screen still blanks and still locks; only powering the machine
down on AC is disabled. Compiled `--strict` against the real schema.

## Solviony Cloud had no management surface (2026-09-16)

Online Accounts said "Solviony Cloud: connected" and stopped there, which
answers the least interesting question about an account. There was nowhere in
the OS to see how much storage was used, what plan it was on, or how many
devices synced to it.

`GET /api/user` on cloud.solviony.com already carried all of it —
`storage_used_bytes`, `storage_quota_bytes`, `subscription_tier`,
`subscription_expires_at`, `sync_devices`, `last_sync_at` — and nothing read
any of it. The Control Center's Online Accounts group now shows a storage bar
and the plan, with "Open Solviony Cloud" (into Files, via the
`solviony-cloud://` scheme) and "Manage on the web".

Verified live: `Storage: 10.7 MB of 5.0 GB used (0%)`, `Plan: free ·
Devices syncing: 1`.

The fetch runs on a worker thread and lands back on the GUI thread through
`QMetaObject.invokeMethod`. A network call on the Qt main thread is what
froze the first-boot wizard for forty seconds; a Settings window that hangs
on open would be the same mistake in a new place.

## One sign-in, every Solviony surface (2026-09-16)

Signing in with Solviony ID was not signing you in to Solviony. It signed you
in to **Solvy**, and to nothing else, for a reason that took a grep to see:

```
solviony-ai/ai_service.py        Session().ensure_cloud_token()   <- heals
solviony_cloud/client.py         Session().cloud_token()          <- does not
control-center/cloud_panel.py    Session().cloud_token()          <- does not
solvionyx-files/cloud_place.py   Session().cloud_token()          <- does not
```

`complete_login()` treats the Cloud exchange as **best-effort** — a Cloud
hiccup must not fail first boot — so a genuinely signed-in account can hold
an access token and no cloud token at all. Only Solvy repaired that. Files
showed no Solviony Cloud place, Settings said "sign in", and
`solviony-cloud` reported not signed in, while Solvy worked perfectly on the
same machine. Every one of those was telling the truth about its own cache
and lying about the account.

Every Cloud consumer that already runs off the UI thread now calls
`ensure_cloud_token()`. **`cloud_token()` stays a pure read** and is still
what Solvy's provider probe and the Files sidebar use — the deadlock that
rule prevents has not gone anywhere.

The Files sidebar needed a second change: it gated the Cloud place on a
*cloud* token, so the user who most needed the repair could not reach it.
Being signed in to Solviony ID is now enough to show the place, and the first
listing — on a worker thread — performs the exchange.

Verified on a live account, one sign-in:

```
Solviony ID      signed in = True
Files sidebar    Cloud place shown = True
Cloud Drive      7 items in Personal
Settings panel   10.7 MB of 5.0 GB | plan free
App Store/Labs   1 app(s) listed
Solvy            configured = True | provider solviony
```

**A cache that can be empty for a legitimate reason must not be the thing
that answers "are you signed in".**

### Screen lock off on idle, deliberately

`org.gnome.desktop.screensaver lock-enabled=false`, asked for directly. The
screen still blanks — `idle-delay` is untouched, so the display still powers
down — it simply does not demand the password again to come back.

**This is a real security trade and it is recorded as one.** An unattended
machine with no lock is readable by anyone who walks up to it: right for a
single-user desktop or a VM on someone's own laptop, wrong for a shared or
portable machine. Settings > Privacy > Screen Lock turns it back on per user.

## Milestone 6: Gaming Edition became a package (2026-09-16)

All of Milestone 6 lived inside `if [ "$GAMING" = "1" ]` in the ISO builder.
That meant **an installed machine could never become a gaming machine** — the
only route was reinstalling the OS, which is precisely the problem the
packaging system exists to end, and gaming had been left behind by it.

`solvionyx-gaming` is now a real package. `apt install solvionyx-gaming`
converts any Solvionyx machine; the `GAMING=1` ISO pre-installs the same
package. **One definition of Gaming Edition instead of two that drift.** It is
deliberately not installed by default and nothing depends on it.

What the scope asked for, and what was actually missing:

| Scope | Before | Now |
|---|---|---|
| Steam, OBS Studio | present | unchanged |
| Vulkan packages | `mesa-vulkan-drivers:i386` only | + `vulkan-tools`, va/vdpau drivers, `mesa-utils` |
| Proton configuration | a README paragraph | + `protontricks` for per-game tweaks |
| Graphics drivers | Mesa; NVIDIA documented | + detection that *names* the problem |
| Gaming dependencies | hand-listed i386 | `steam-libs-i386` via steam-installer, verified |
| Performance tweaks | one sysctl | + GameMode and MangoHud defaults |

**`solvionyx-gaming-check` exists because everything can be individually
present and the whole still not work.** It checks i386, the GPU vendor, the
**renderer**, Vulkan, the sysctl, and the packages. The renderer check is the
one that earns its keep: a Vulkan loader, an ICD and a GPU can all be correct
while llvmpipe quietly software-renders everything — it reports itself as a
perfectly valid device and is thirty times too slow to play anything. That is
exactly the state of the test VM.

`/etc/gamemode.ini` is **seeded from postinst, not packaged**. Debian's
`gamemode` may or may not ship that path and `apt-file` was not available to
prove it either way; a dpkg file conflict would fail the install outright,
while seeding-if-absent cannot conflict and cannot overwrite an
administrator's tuning. Verified against the built .deb: 7 files, 0 conflicts
with anything installed, 37 dependency packages all satisfiable.

**Performance tuning stays on-demand.** GameMode applies the CPU governor,
I/O priority and screensaver inhibit only while a game runs and reverts on
exit. The only permanent kernel change is `vm.max_map_count`, the value Valve
ships on the Steam Deck, plus a raised inotify watch limit for Proton
prefixes. A desktop permanently in game mode is just a desktop with worse
power behaviour.

`release.sh`'s package-count gate now derives the expected number from
`build-packages.sh`'s own `ALL` list. It was hardcoded to 8; adding a ninth
package would have sailed past it, and a package silently not being published
is the failure that gate is for.

**NOT VERIFIED, and cannot be here:** no game has been launched. The test VM
renders through `swrast` with no GPU passed through, so Steam, Proton,
GameMode's governor switching and the MangoHud overlay are unexercised. The
packaging, dependency resolution, file-conflict safety and the readiness
check are verified; actual gameplay needs real hardware.

### Three bugs the first real run of the readiness check exposed (2026-09-16)

Installed and run on a real machine, and every one of these was invisible
until then:

- **`lspci` class matching missed the actual device.** The check looked for
  `VGA compatible|3D controller`; UTM presents its GPU as PCI class 0380,
  "Display controller", so the tool reported "no display adapter" on a
  machine that plainly had one. A diagnostic that cannot see the device sends
  you looking in the wrong place.
- **`re.search(r"virtio|VirtIO", line)` never matched "Virtio".** Neither
  alternative is the string that appears. Case-insensitive now — the branch
  was written specifically for the machine it then failed to recognise.
- **Splitting a PCI line on ":" to get the device name** yields
  `1050] (rev 01)`, because a PCI line is full of colons: slot, class code and
  vendor:device. The name is what follows the class bracket.

Also: "could not determine the renderer" blamed a missing `mesa-utils` when
the real reason was no `DISPLAY` over SSH. `glxinfo` is present and correct;
there is simply no display to query. It now distinguishes the two, because
telling someone to install a package they already have is worse than saying
nothing.

**The microphone indicator in the top bar is not evidence the microphone
works.** It appeared once solvy-voice-agent was healthy, because GNOME shows
it whenever something holds the capture device open. `arecord` still returns
44 bytes -- a WAV header and zero samples. Holding a device open and
receiving audio from it are different things.

## Control Center redesign (2026-09-16)

One long dark column built from `ui/main.ui`, with Quick Actions below the
fold, replaced by the Aurora layout: a dark section rail, a hero, and a grid
of cards with a right-hand status rail.

`main.ui` is **no longer loaded**. The layout is nested and property-driven in
ways Designer expresses badly, and most sections were already being built in
Python anyway. Every piece of logic behind it is unchanged — the same status
readers, the same `_UpdatesWorker`, the same Solviony ID and Cloud paths —
wired to widgets carrying the same attribute names, so 22 methods moved across
untouched.

**No stylesheet strings are built in Python.** State is a Qt property
(`[state="good"]`) that `ui/style.qss` selects on, so appearance stays
somewhere it can be read all at once. Qt does not restyle on a property
change by itself; `unpolish`/`polish` is required and is done in one place.

**Absent hardware is reported as absent.** There is no battery on this
machine, so the rail says "On AC power" rather than inventing one or showing
"Unknown" — and `display_state()` returning nothing over SSH is a fact about
the session, not a fault.

Sections without real content **launch the tool that actually configures
them** (Network, Power, Personalization → gnome-control-center; Applications →
the App Store). An empty page that looks implemented is a bug report waiting
to happen.

### The hero rescaled a 2 MB PNG on every repaint

`Hero.paintEvent` did a `SmoothTransformation` scale of a 1024x1536 wallpaper
every single time Qt asked it to paint. Qt repaints far more often than it
resizes. Measured on the target machine:

```
40 repaints uncached :  3.3 ms each
40 repaints cached   :  0.1 ms each      41x
```

Now scaled and scrimmed once per size. On a machine with no GPU, where the
whole desktop is composited on the CPU, that class of waste is not academic.

**Operational note: do not `import -window root` on a software-rendered VM.**
Capturing the full screen through swrast, while a Qt app was rendering, left
the VM unresponsive and it ended up rebooting. Verify a GUI by reading widget
values under `QT_QPA_PLATFORM=offscreen`, which costs nothing and answers the
same questions.

## Firewall and end-to-end encryption (2026-09-16)

### There was no packet filter at all

Not ufw, not firewalld, not even `iptables` or `nftables` installed. Every
Solvionyx machine accepted whatever reached it, while the Control Center's
Security card said "Active" whenever the ufw **binary** existed — which is a
different question, and was answering it wrongly on a machine where ufw was
absent entirely.

`solvionyx-security` installs ufw with deny-incoming / allow-outgoing.

**The SSH rule is added BEFORE the default policy starts dropping packets,**
and that ordering is not cosmetic: on a machine administered over SSH, the
connection being used to enable the firewall is the one a deny-incoming
default cuts. `_ssh_in_use()` checks `is-active` **and** `is-enabled` —
checking only the first locks out a machine whose sshd is momentarily
stopped and comes back after reboot into a firewall that drops it; checking
only the second misses an sshd started by hand, which is exactly the session
someone would be running this over. Verified returning True on the live
machine before anything was enabled.

Multicast DNS is allowed, because a firewall that silently stops printers and
shared drives appearing reads as a broken network rather than as protection.

`solvionyx-firewall --json` answers the status question **without root**, by
reading `/etc/ufw/ufw.conf` and asking systemd — `ufw status` needs root, and
the Control Center must stay unprivileged. The Security card now claims
"Protected" only when the firewall is genuinely up.

### The Vault: end-to-end encryption that means what it says

`solviony_cloud/vault.py`. Files are encrypted **on the machine** with
AES-256-GCM under a key derived by scrypt from a passphrase that is never
transmitted. Solviony Cloud stores ciphertext it cannot read.

Nothing is hand-rolled: AESGCM and Scrypt from `python3-cryptography`.
Container is self-describing (`SOLVAULT1` magic as AEAD associated data,
per-vault salt, **per-file nonce**), so files stay readable by later code.
**The original filename is inside the encrypted body** — a server that can
read `tax-return-2026.pdf` learns most of what the file was going to tell it,
so uploads carry opaque `.svault` names.

Proved end to end against the real service:

```
scrypt at shipped cost              : 0.110s per unlock
name the server sees                : c9346aa5…svault
canary present in what server stored: False
decrypted name                      : private-notes.txt
decrypted contents match            : True
```

18 tests, and the ones that matter are the adversarial ones — a round-trip
test proves almost nothing about encryption. Wrong passphrase, a single
flipped bit, truncation, a nonce swapped in from another file, and a foreign
file are each required to FAIL rather than return plausible garbage. Also
asserted: 200 encryptions produce 200 distinct nonces, identical plaintext
never produces identical ciphertext, and the metadata contains no key
material.

**What the Vault does not promise, recorded so nobody assumes otherwise:**
lose the passphrase and the data is gone — a reset would be the back door
this removes; no server-side thumbnails, previews or search for Vault files,
because the server cannot decrypt them; and no sharing yet, which needs key
exchange with the recipient. That is why the Vault is a *folder* rather than
a mode: the rest of the Drive keeps working and the user chooses what is
worth the trade.

**Full-disk encryption is NOT done.** `cryptsetup` is in no package list and
the installer's custom shellprocess flow has no LUKS step, so data at rest on
the device itself is still unprotected. That is a separate, larger piece of
installer work and should not be confused with the Vault, which protects data
in the cloud.

## Full-disk encryption was configured in a file nothing reads (2026-09-16)

`branding/calamares/settings.conf` carried:

```yaml
partition:
  encryption:
    enabled: true
```

**Calamares has no top-level `partition` key in settings.conf.** Partition
settings come from `partition.conf`, and the real `partition.conf` at the repo
root contained no encryption setting at all. So the config read as though
full-disk encryption were switched on, the installer never offered it, and
every Solvionyx machine installed so far has an unencrypted root filesystem —
confirmed on the test install: plain ext4 on vda2, `cryptsetup` not even
present.

Now `enableLuksAutomatedPartitioning: true` in `partition.conf`, which is
where it takes effect: the Erase-disk flow gains an "Encrypt system" checkbox
and a passphrase field, root goes into a LUKS container, and the EFI system
partition stays unencrypted because firmware has to read it.

**An encrypted install does not boot without `cryptsetup-initramfs`,** which
was in no package list. Those hooks are what ask for the passphrase before
the root filesystem exists; without them the machine stops at an initramfs
prompt that cannot unlock anything — with the user's data already encrypted
behind a key nothing can now use. Both packages added.

`build/check_luks_support.sh` fails the build when the installer offers
encryption and the image cannot boot it. It runs in the **first second** of
the builder, not the last, because the alternative is discovering it after a
45-minute build and an install over somebody's disk. It matches whole lines:
`cryptsetup` is a substring of `cryptsetup-initramfs`, so a loose grep would
report the second as satisfying a check for the first. A/B'd both ways.

**NOT VERIFIED, and it needs to be before anyone relies on it:** no encrypted
install has been performed. The config parses, the gate holds and the packages
are present, but an actual build → install → reboot → unlock cycle has not
been run. Getting FDE wrong produces an unbootable machine, so that test is
worth doing deliberately rather than assuming the config is sufficient.

## The desktop extension leaked a timer per enable/disable cycle (2026-09-16)

The reported symptom was "the OS keeps becoming unresponsive". It was
gnome-shell drowning in errors from this repo's own extension. A single
13-minute session logged **238** `Object St.Label ... has been already
disposed` and **714** `clutter_text_set_text: assertion 'CLUTTER_IS_TEXT
(self)' failed`.

**Clutter destroys children from C, and a JS subclass's `destroy()` override
is never called for them.** `disable()` calls `this._surface.destroy()`;
everything inside it is disposed directly, so the cleanup written in
`destroy()` never ran. The 1-second clock timer outlived the labels it
updates and kept writing to disposed objects — forever, and one more leaked
timer per enable/disable cycle, which means per extension reload, per unlock.

The `try/catch` around the tick never helped: GJS logs these as **warnings,
not JS exceptions**, so nothing was ever caught and nothing ever stopped.

The `destroy` **signal** is emitted in both teardown paths and is the only
reliable hook. Every timer in `solvionyx-desktop` (3) and
`solvionyx-dashboard` (5) now connects it and sets a `_destroyed` flag the
callback checks. `solvionyx-greeter` needed no change: its timer lives on a
plain extension object, where `disable()` genuinely is called, and the
callback self-terminates.

### Testing an extension fix requires restarting gnome-shell

The first verification said the fix had failed — 5 disable/enable cycles
produced 186 fresh errors. It had not failed; **it had never run.**

GNOME Shell 43 caches extension modules. `gnome-extensions disable` then
`enable` re-runs the cached module and **does not re-read the file**. The
give-away was in the stack traces: they pointed at lines 369/375/376, which
in the installed file are a quote label — the clock writes are at 416/417.
Those were the OLD file's line numbers.

The timing confirmed it: booted 15:51, gnome-shell started 15:51:24,
`solvionyx-shell .20` configured at 15:52:14 — fifty seconds after the shell
had already loaded the extension. (The file's 15:42 mtime is the build time,
which dpkg preserves; it is not when the file was installed.)

After a real shell restart, the identical test on the identical machine:

```
old code : 186 disposed-object errors, 558 clutter assertions
new code :   0 errors,                   0 assertions
```

**`gnome-shell --replace` is not a clean way to do this.** The replacement
process runs outside gnome-session's management, and extensions then refuse
to enable — `gnome-extensions enable` reports success and leaves them
DISABLED. Nothing persistent breaks (`enabled-extensions` and the theme name
in gsettings are untouched) and a normal log out / log in restores everything,
but the right way to reload an extension is to log out, not to replace the
shell under a live session.

## A live-image service was enabled on installed systems (2026-09-16)

`solvionyx-gdm-config.service` writes:

```
AutomaticLoginEnable=true
AutomaticLogin=liveuser
```

There is no `liveuser` on an installed machine. Had it ever succeeded, GDM
would have tried to auto-log-in an account that does not exist and the login
screen would have been unusable.

**It never broke a login only because it was also broken.** The unit carried
`DefaultDependencies=no`, which drops the implicit ordering after
`sysinit.target`, so it ran before the root filesystem was remounted
read-write and failed on **every boot**:

```
/usr/local/bin/solvionyx-gdm-config: line 7:
    /etc/gdm3/custom.conf: Read-only file system
```

That is also why systemd sat permanently `degraded` — the one visible symptom,
ignored for weeks because the machine otherwise worked. **One bug cancelling
another is not a safety mechanism**, and it took a real install to find, not
review.

Fixed in four places, because each covers machines the others do not:

- **The script refuses to run without `liveuser`.** The user is the right
  test, not the boot mode: liveuser exists only on the live image, which is
  exactly when this should act.
- **The unit no longer sets `DefaultDependencies=no`**; it gains
  `After=local-fs.target`, `RequiresMountsFor=/etc` and
  `ConditionPathExists=/home/liveuser`. It still has to precede the display
  manager, which `Before=` already guarantees — it never needed to precede the
  filesystem.
- **`solvionyx-cleanup-installer` deletes the unit, its enablement symlink and
  the script at install time**, and removes `/etc/gdm3/custom.conf` if it
  already contains `AutomaticLogin=liveuser` — deleting the writer does
  nothing if the line is already on disk.
- **`solvionyx-defaults`' postinst disables it on machines already installed**,
  guarded on `id -u liveuser` so it is never disabled on the live image, and
  clears the failed state so `systemctl --failed` means something again.

Verified by running the shipped script on a real installed system: it printed
"no liveuser on this system; leaving GDM alone", exited 0, and left
`/etc/gdm3/custom.conf` untouched.

## Two store launchers, one letter apart (2026-09-16)

A report about "the current Solviony store" turned out to be a screenshot of
**GNOME Software**. Both of these were installed:

```
solviony-store.desktop   Name=Solviony Store        Exec=gnome-software
solvionyx-store.desktop  Name=Solvionyx App Store   Exec=/usr/share/solvionyx/store/...
```

`solviony` and `solvionyx`. The native store had been built, packaged and
installed for days and had almost certainly never been opened.

The builder no longer installs the gnome-software alias (the file stays in
the tree — it is the right fallback if an edition ever ships without the
native store), and `solvionyx-defaults`' postinst removes it from machines
that have both. The store is now a dock favourite, so it does not have to be
found in the app grid at all.

**Near-identical names for things that do different jobs are a defect, not a
cosmetic issue.** Nothing in the build would ever have caught this.

## App Store redesign (2026-09-16)

Sidebar rail, hero, category tiles, featured grid and a right-hand rail of
updates and collections.

**The backend already returned everything the design needed** — 8 categories
with colours, featured apps, 4 collections, an update count — and the old
single-column window displayed a fraction of it. This was a presentation
change, not a data one: `store_backend.py` is untouched and 15 methods moved
across unchanged.

`HeroBanner` caches its scaled pixbuf per size, for the reason the Control
Center's hero had to: rescaling a ~2 MB PNG on every draw measured 3.3 ms
versus 0.1 ms cached, and GTK redraws far more often than it resizes.

`ColourChip` is drawn with cairo rather than styled, because the backend
already supplies a colour per category and the alternative is eight style
classes differing in one value.

**"All Apps", "Top Rated" and "New & Updated" show the catalogue rather than a
sorted subset.** The backend has no popularity or recency signal, and an
ordering invented in the client would be a lie dressed as a feature. They are
honest placeholders until the data exists.

### One more duplicated-group trap

Appending `[org.gnome.shell]` to the UX override created a **second** group of
that name — not a syntax error, which is why it is worth avoiding: the blocks
drift and the later one silently wins. Merged into the existing group.

And the validation that "passed" first time was a false positive: the scp had
failed, `/tmp/gs` did not exist, and `glib-compile-schemas` errored while the
`&&` still ran the success message. Re-validated against 175 real schema
files, `--strict`, clean.

### Reparenting order deleted the card text (2026-09-16)

The Labs page rendered an icon, a "Get" button, and nothing else -- no app
name, no summary. Reported from a screenshot; confirmed by walking the
widget tree, which contained exactly one label: `[('Get', True)]`.

```js
click.add(text)      // FAILS: text already has a parent
self.remove(text)    // so this deletes it from the card
```

**GTK refuses to add a widget that already has a parent.** The EventBox stayed
empty, the following `remove()` took the name and summary out of the card, and
the failure is a console warning rather than an exception -- so nothing
stopped. Unparent first, then reparent.

Two other things the same report surfaced:

- **"Get" launched a browser with no warning.** A Labs app whose download is a
  web page is the publisher's choice, not an error -- the one published app's
  `download_url` is `https://solvionyhub.com` -- but the user should be asked
  before their browser opens, not told afterwards in a status line. There is
  now a confirmation naming the host.
- **A Labs app with no published icon showed a generic cog**, which reads as
  "system utility". It gets the Solviony mark instead. `icon_for()` also now
  recognises that a Labs icon is an absolute path already downloaded by
  `labs_panel`, not an AppStream basename to hunt for in Debian's catalogue
  directories where it will never be.
