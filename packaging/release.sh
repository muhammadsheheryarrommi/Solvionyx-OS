#!/bin/bash
# Cut and publish a Solvionyx release. One command, from this Mac.
#
#     bash packaging/release.sh                  # bump the counter, publish
#     bash packaging/release.sh 2026.09.16.1     # publish this exact version
#     bash packaging/release.sh --dry-run        # build and verify, publish nothing
#
# WHY THIS EXISTS
# ---------------
# Nine manual steps, run eight times in one evening. Three of them went wrong
# at least once, and each failure was silent until a later check caught it:
#
#   * forgetting to bump version.sh  -> the publish reaches nobody, because apt
#     only acts on a GREATER version, and says nothing about it;
#   * rsyncing individual files to the build VM instead of the tree -> shipped
#     packages built from stale sources (caught only by unpacking the .deb);
#   * forgetting chown on the server -> root-owned files under a vhost that
#     deploys as another user.
#
# None of those are interesting problems. They are the cost of doing the same
# nine things by hand, and that cost compounds every release.
#
# THE TOPOLOGY, WHICH IS WHY THIS IS NOT JUST A LOOP
# --------------------------------------------------
# The work is split across two machines and neither can do it alone:
#
#   Lima VM   dpkg-deb, apt-ftparchive, gpg, and the repository signing key.
#             No route to solviony.com.
#   this Mac  the SSH key for solviony.com. No dpkg-deb, no apt-ftparchive.
#
# So: build in the VM, carry the tree to the Mac, push from the Mac. That is
# the dance this script performs, in the right order, every time.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
. "$SCRIPT_DIR/version.sh"

VM_SSH=(ssh -F "$HOME/.lima/solvionyx-build/ssh.config" -o BatchMode=yes lima-solvionyx-build)
VM_TREE="~/Solvionyx-OS"
WEB_SSH="${SOLVIONYX_REPO_SSH:-solviony}"
WEB_PATH="${SOLVIONYX_REPO_PATH:-/var/www/vhosts/solviony.com/httpdocs/public/os}"
WEB_OWNER="${SOLVIONYX_REPO_OWNER:-solviony.com_yovljyzx6c:psacln}"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/solvionyx-release-XXXXXX")"

DRY_RUN=0
TARGET_VERSION=""
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    -*) printf 'unknown option: %s\n' "$arg" >&2; exit 2 ;;
    *) TARGET_VERSION="$arg" ;;
  esac
done

step()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
ok()    { printf '    \033[32m%s\033[0m\n' "$*"; }
warn()  { printf '    \033[33m%s\033[0m\n' "$*"; }
die()   { printf '\n\033[31mFAILED: %s\033[0m\n' "$*" >&2; rm -rf "$STAGE"; exit 1; }
trap 'rm -rf "$STAGE"' EXIT

# ---------------------------------------------------------------------------
step "0. Preflight"
# ---------------------------------------------------------------------------
"${VM_SSH[@]}" true 2>/dev/null || die "cannot reach the Lima build VM (is it running? limactl start solvionyx-build)"
ok "build VM reachable"
ssh -o BatchMode=yes -o ConnectTimeout=15 "$WEB_SSH" true 2>/dev/null \
  || die "cannot reach $WEB_SSH over SSH"
ok "$WEB_SSH reachable"

# A dirty tree is not fatal -- this repo is not always committed mid-session --
# but publishing from one means the released version cannot be reproduced.
if git -C "$REPO_ROOT" rev-parse --git-dir >/dev/null 2>&1; then
  if [ -n "$(git -C "$REPO_ROOT" status --porcelain 2>/dev/null)" ]; then
    warn "working tree has uncommitted changes -- this release will not be reproducible from git"
  else
    ok "working tree clean ($(git -C "$REPO_ROOT" rev-parse --short HEAD))"
  fi
fi

# ---------------------------------------------------------------------------
step "1. Version"
# ---------------------------------------------------------------------------
CURRENT="$SOLVIONYX_VERSION"
if [ -n "$TARGET_VERSION" ]; then
  NEW="$TARGET_VERSION"
else
  # Bump the trailing counter, or start today at .1 if the date has rolled.
  TODAY="$(date +%Y.%m.%d)"
  case "$CURRENT" in
    "$TODAY".*) NEW="$TODAY.$(( ${CURRENT##*.} + 1 ))" ;;
    *)          NEW="$TODAY.1" ;;
  esac
fi

# apt only acts on a GREATER version. Publishing an equal or lower one reaches
# nobody and reports no error, which is the single most expensive mistake this
# script exists to prevent -- so it is checked with dpkg's own comparison
# rather than string ordering.
"${VM_SSH[@]}" "dpkg --compare-versions '$NEW' gt '$CURRENT'" 2>/dev/null \
  || die "$NEW is not greater than the current $CURRENT -- apt would ignore it silently"
ok "$CURRENT -> $NEW"

# EXPECT_VERSION is what the artefacts should actually carry, which is not
# always $NEW. A dry run deliberately does not write version.sh, so the
# packages it builds carry $CURRENT -- and checking them against $NEW made the
# dry run fail on a correct build. Caught by running it.
if [ "$DRY_RUN" -eq 0 ]; then
  perl -pi -e "s/\Q$CURRENT\E/$NEW/g" "$SCRIPT_DIR/version.sh" \
    || die "could not update version.sh"
  grep -q "$NEW" "$SCRIPT_DIR/version.sh" || die "version.sh did not take the new version"
  ok "version.sh updated"
  EXPECT_VERSION="$NEW"
else
  warn "dry run: version.sh left at $CURRENT, so the build will produce $CURRENT"
  EXPECT_VERSION="$CURRENT"
fi

# ---------------------------------------------------------------------------
step "2. Sync the WHOLE tree to the build VM"
# ---------------------------------------------------------------------------
# --delete and the whole tree, never individual files. Copying single files is
# how .2 shipped with URLs that had already been fixed on this Mac: the change
# existed here and the package was built there.
"${VM_SSH[@]}" "rsync -a --delete \
    --exclude=.git --exclude=solvionyx_build --exclude='*.iso' --exclude='*.log' \
    --exclude=__pycache__ --exclude='packaging/out' --exclude='packaging/repo' \
    '$REPO_ROOT/' $VM_TREE/" 2>/dev/null || die "tree sync to the build VM failed"
ok "tree synced"

# ---------------------------------------------------------------------------
step "3. Build packages"
# ---------------------------------------------------------------------------
BUILD_LOG="$STAGE/build.log"
"${VM_SSH[@]}" "cd $VM_TREE && rm -rf packaging/out && bash packaging/build-packages.sh" \
  > "$BUILD_LOG" 2>&1 || { sed 's/^/    /' "$BUILD_LOG"; die "package build failed"; }
BUILT="$(grep -c 'built ' "$BUILD_LOG")"
# The floor tracks what build-packages.sh's ALL list actually contains, so
# adding a package cannot silently stop being published while this gate keeps
# passing on the old count.
EXPECTED_PKGS="$(awk '/^ALL=/,/"$/' "$SCRIPT_DIR/build-packages.sh" \
                 | tr -d 'ALL="' | tr ' ' '\n' | grep -c 'solvionyx-\|solviony-')"
[ "${EXPECTED_PKGS:-0}" -ge 8 ] || EXPECTED_PKGS=8
[ "$BUILT" -ge "$EXPECTED_PKGS" ] || { sed 's/^/    /' "$BUILD_LOG"; die "expected $EXPECTED_PKGS packages, built $BUILT"; }
ok "$BUILT packages built"
grep -q 'shipping the source enabled' "$BUILD_LOG" \
  && ok "apt source will ship ENABLED" \
  || warn "apt source will ship DISABLED (repository did not answer during the build)"

# ---------------------------------------------------------------------------
step "4. Verify the packages carry this version"
# ---------------------------------------------------------------------------
# Reads the built artefacts rather than trusting the build log, because the
# thing that goes wrong is content, not exit status.
"${VM_SSH[@]}" "cd $VM_TREE && for d in packaging/out/*.deb; do
    v=\$(dpkg-deb -f \"\$d\" Version)
    [ \"\$v\" = '$EXPECT_VERSION' ] || { echo \"\$d has version \$v, expected $EXPECT_VERSION\"; exit 1; }
  done" 2>/dev/null || die "a built package does not carry version $EXPECT_VERSION"
ok "all packages report $EXPECT_VERSION"

# ---------------------------------------------------------------------------
step "5. Build and sign the repository"
# ---------------------------------------------------------------------------
"${VM_SSH[@]}" "cd $VM_TREE && bash packaging/publish-repo.sh --local" \
  > "$STAGE/repo.log" 2>&1 || { sed 's/^/    /' "$STAGE/repo.log"; die "repository build failed"; }
ok "repository built and signed"

if [ "$DRY_RUN" -eq 1 ]; then
  step "Dry run complete"
  ok "built and verified $EXPECT_VERSION; nothing was published (a real run would publish $NEW)"
  exit 0
fi

# ---------------------------------------------------------------------------
step "6. Carry it to this Mac"
# ---------------------------------------------------------------------------
# tar on its OWN stream. Running the build and the tar in one ssh invocation
# once mixed log output into the archive and produced "Unrecognized archive
# format" on the other end.
"${VM_SSH[@]}" "cd $VM_TREE/packaging && tar -czf - repo" > "$STAGE/repo.tar.gz" 2>/dev/null \
  || die "could not pull the repository out of the build VM"
tar -xzf "$STAGE/repo.tar.gz" -C "$STAGE" || die "the pulled archive is not readable"
[ -f "$STAGE/repo/dists/$SOLVIONYX_REPO_SUITE/InRelease" ] || die "no InRelease in the pulled repository"
ok "$(find "$STAGE/repo" -name '*.deb' | wc -l | tr -d ' ') packages carried over"

# ---------------------------------------------------------------------------
step "7. Publish"
# ---------------------------------------------------------------------------
# --delay-updates so the indices never describe packages that have not landed:
# a client fetching mid-sync would otherwise get a Packages file naming a .deb
# that 404s.
rsync -a --delete --delay-updates "$STAGE/repo/" "$WEB_SSH:$WEB_PATH/" \
  || die "rsync to $WEB_SSH failed"
ok "uploaded"

# Ownership, every time. Forgetting it once left root-owned files under a
# vhost that deploys as another user -- invisible until a deploy failed.
ssh -o BatchMode=yes "$WEB_SSH" \
  "chown -R '$WEB_OWNER' '$WEB_PATH' && \
   find '$WEB_PATH' -type d -exec chmod 755 {} \; && \
   find '$WEB_PATH' -type f -exec chmod 644 {} \;" 2>/dev/null \
  || die "could not set ownership on the published tree"
ok "ownership and modes set"

# ---------------------------------------------------------------------------
step "8. Verify what the world can actually see"
# ---------------------------------------------------------------------------
# Fetched over HTTPS from outside, not read off the server's disk. The
# question is what a client gets, and only a client can answer it.
sleep 2
INDEX="$(curl -fsS --max-time 90 \
  "$SOLVIONYX_REPO_URL/dists/$SOLVIONYX_REPO_SUITE/main/binary-amd64/Packages" 2>/dev/null)" \
  || die "the published Packages index is not fetchable"

BAD=0
while read -r pkg ver; do
  [ -z "$pkg" ] && continue
  if [ "$ver" != "$NEW" ]; then printf '    %s is %s, expected %s\n' "$pkg" "$ver" "$NEW"; BAD=1; fi
done < <(printf '%s\n' "$INDEX" | awk '/^Package:/{p=$2} /^Version:/{print p, $2}')
[ "$BAD" -eq 0 ] || die "the published index disagrees with this release"
ok "$(printf '%s\n' "$INDEX" | grep -c '^Package:') packages published at $NEW"

curl -fsS --max-time 90 -o "$STAGE/InRelease" \
  "$SOLVIONYX_REPO_URL/dists/$SOLVIONYX_REPO_SUITE/InRelease" 2>/dev/null \
  || die "InRelease is not fetchable"
if command -v gpgv >/dev/null 2>&1; then
  gpgv --keyring "$SCRIPT_DIR/keys/solvionyx-archive-keyring.gpg" "$STAGE/InRelease" \
    >/dev/null 2>&1 && ok "signature verifies against the shipped public key" \
    || die "InRelease does not verify against packaging/keys/ -- clients will reject this repository"
else
  warn "gpgv not present; signature not verified from here"
fi

printf '\n\033[32mReleased %s\033[0m\n' "$NEW"
printf 'Machines will offer it on their next check, or immediately with:\n'
printf '    sudo apt update && sudo apt upgrade\n'
