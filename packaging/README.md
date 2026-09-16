# Shipping fixes without reinstalling

Until now, every fix meant rebuilding the ISO and reinstalling the machine.
That is not because updates were hard — it is because of one specific thing:

`build/builder_v6_ultra.sh` **copies** Solvionyx's own files straight into the
chroot. Files installed that way belong to no package. `apt upgrade` has
nothing to upgrade, however many times it runs, and GNOME Software shows
nothing to install. The update mechanism was never missing; the packages were.

These scripts fix that.

## The shape

| Piece | What it is |
|---|---|
| `version.sh` | The one place the version and repo URL are defined |
| `build-packages.sh` | Builds eight `.deb`s from this tree into `packaging/out/` |
| `publish-repo.sh` | Signs them into an APT repo and rsyncs it to the host |
| `keys/` | The repo's **public** key only. The secret half never lives here |

## The packages

| Package | Holds |
|---|---|
| `solvionyx-keyring` | The apt source and the key that verifies it |
| `solvionyx-theme` | Aurora GTK theme, icon theme, wallpapers, greeter backgrounds |
| `solvionyx-shell` | The dashboard, desktop and greeter shell extensions |
| `solvionyx-welcome` | Welcome screen and the first-boot sequence |
| `solviony-id` | Device-flow client, CLI, sign-in dialog, refresh agent |
| `solvionyx-ai` | Solvy: service, launcher, tray, quick-ask |
| `solvionyx-settings` | Control Center, update manager and timer |
| `solvionyx-defaults` | The dconf profile and system database directory |

## Publishing a fix

```bash
# 1. edit whatever is broken
# 2. release it
bash packaging/release.sh
```

That is the whole thing. `release.sh` bumps the version, syncs the tree to the
build VM, builds, verifies the artefacts carry the version, signs the
repository, carries it back, publishes, fixes ownership, and then fetches the
published index over HTTPS to confirm what a client actually sees.

```bash
bash packaging/release.sh --dry-run        # build and verify, publish nothing
bash packaging/release.sh 2026.09.16.1     # publish an exact version
```

### Why it is a script and not a list of steps

The list of steps was nine long and was run eight times in one evening. Three
of them went wrong at least once, and every failure was silent:

| Missed step | What happened |
|---|---|
| bump `version.sh` | The publish reached nobody. apt only acts on a **greater** version and reports nothing when it does not. |
| sync the whole tree | `.2` shipped packages built from stale sources, because individual files had been copied to the build VM instead of the tree. Found only by unpacking the `.deb`. |
| `chown` after rsync | Root-owned files under a vhost that deploys as another user. Invisible until a deploy failed. |

`release.sh` checks the version with `dpkg --compare-versions` rather than
string ordering, reads the version back out of the built `.deb` files rather
than trusting the build log, and verifies the published signature with `gpgv`
against the same public key the OS ships — so a repository clients would
reject fails the release instead of going live.

### The two-machine split

Neither machine can do this alone, which is why the script orchestrates both:

| | has | lacks |
|---|---|---|
| Lima build VM | `dpkg-deb`, `apt-ftparchive`, `gpg`, the signing key | any route to the web host |
| this Mac | the SSH key for the web host | `dpkg-deb`, `apt-ftparchive` |

`SOLVIONYX_REPO_SSH` (an SSH alias) and `SOLVIONYX_REPO_HOST` (a DNS name in
URLs) are **not interchangeable**. `ssh solviony.com` connects as the local
user with no key and fails; `ssh solviony` is the configured alias. Conflating
them broke the first run of this script and was a latent bug in
`publish-repo.sh`'s own `publish()`, which had never been exercised.

Every installed machine picks it up through the path it already has: `apt`,
GNOME Software, or the existing `solvionyx-update-agent` timer. No new client
code — all three are apt/PackageKit front ends.

**Bump the version for every publish.** apt's only question is "is the offered
version greater than the installed one". Publishing twice at the same version
means the second publish reaches nobody, silently, with no error to notice.

## The first publish takes two passes

An apt source whose `Release` file 404s is **not** inert. apt treats it as an
error, so *every* `apt-get update` on the machine fails — and it failed an ISO
build once, at the unrelated i386/Wine step, with:

```
E: The repository 'https://solviony.com/os aurora Release' does not have a Release file.
[ERROR] apt-get update failed after enabling i386 for Wine
```

On a user's machine the same thing is a permanent red error in Software
Updates.

So `build-packages.sh` **probes the repository** before writing
`solvionyx.sources`, and ships it with `Enabled: no` when nothing answers.
Before the very first publish there is by definition nothing to answer, so:

```bash
bash packaging/build-packages.sh      # source ships disabled — nothing exists yet
bash packaging/publish-repo.sh        # repo goes live; it tells you to do the next two
bash packaging/build-packages.sh solvionyx-keyring   # now the probe succeeds
bash packaging/publish-repo.sh        # publish the enabled source
```

`publish-repo.sh` detects this exact state and prints those last two commands,
so it is not something to remember. Every publish after the first is the
normal two-command flow above.

`test_iso.sh` checks the same invariant from the other end: an **enabled**
source must have a reachable `Release`, or the image fails the test.

## Two things that are easy to get wrong

**The signing key.** `publish-repo.sh` creates it in
`$SOLVIONYX_REPO_GNUPGHOME` (default `~/.solvionyx-repo-gnupg`), outside this
repository, and exports only the public half into `packaging/keys/`. The export
step refuses to write a file whose first OpenPGP packet is a secret-key packet,
so a mistyped `--export-secret-keys` fails loudly instead of committing a
private key — see CLAUDE.md Hard Rule 1 for why that guard exists.

For CI, inject the secret key from a secret store into `$GNUPGHOME` at publish
time. It should never be in git, in the image, or on a developer laptop that
does not publish.

**The User Themes diversion.** `solvionyx-shell` uses `dpkg-divert` to replace
`user-theme`'s `metadata.json`, because Debian ships it without a
`session-modes` key and gnome-shell then defaults it to `['user']` — which is
why the Aurora theme never reached the login or lock screen. A diversion is
used rather than editing the file in place because a diversion survives
`gnome-shell-extensions` being upgraded, and is undone automatically when
`solvionyx-shell` is removed. An in-place edit would be reverted by the next
upgrade with nothing to notice it had happened.

## What this deliberately does not do

- No Debian **source** packages, no `dpkg-buildpackage`, no lintian-clean
  archive compliance. These are binary packages for a first-party repository
  serving one distribution.
- No custom update client. apt already solves signature verification, partial
  downloads, dependency ordering and unattended scheduling, and anything
  written here would be a worse version of it.
- No kernel, Mesa or base-system packages. Those come from Debian and should
  keep coming from Debian.
