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
