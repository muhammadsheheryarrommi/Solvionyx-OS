#!/bin/bash
# Build and publish the Solvionyx APT repository.
#
#   packaging/publish-repo.sh --export-key   create/locate the signing key and
#                                           export ONLY its public half into
#                                           packaging/keys/
#   packaging/publish-repo.sh --local        build the repo tree under
#                                           packaging/repo/ and stop
#   packaging/publish-repo.sh                build it and rsync to the host
#
# WHY A FLAT-ISH SUITE REPO AND NOT reprepro/aptly
# ------------------------------------------------
# Because this serves one architecture, one suite and one component, and the
# entire job is: a Packages index, a Release file, and a signature over it.
# reprepro would add a database, a config language and a pool layout to manage
# for exactly the same result. If this ever grows multiple suites or source
# packages, swap it then -- not before.
#
# SIGNING
# -------
# The private key NEVER lives in this repository (CLAUDE.md Hard Rule 1). It
# lives in $SOLVIONYX_REPO_GNUPGHOME on whichever machine publishes, and CI
# should inject it from a secret. Only the public key is exported into
# packaging/keys/, which ships inside solvionyx-keyring and is meant to be
# world-readable.
#
# Both InRelease (inline-signed) and Release.gpg (detached) are produced. apt
# prefers InRelease; the detached form is there for anything older.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=version.sh
. "$SCRIPT_DIR/version.sh"

DEB_DIR="${SOLVIONYX_PKG_OUT:-$SCRIPT_DIR/out}"
REPO_DIR="$SCRIPT_DIR/repo"
KEY_DIR="$SCRIPT_DIR/keys"
POOL="pool/$SOLVIONYX_REPO_COMPONENT"
DIST="dists/$SOLVIONYX_REPO_SUITE"

log()  { printf '[repo] %s\n' "$*"; }
fail() { printf '[repo] ERROR: %s\n' "$*" >&2; exit 1; }

for c in gpg apt-ftparchive; do
  command -v "$c" >/dev/null 2>&1 || \
    fail "$c not found (apt install gnupg apt-utils)"
done

export GNUPGHOME="$SOLVIONYX_REPO_GNUPGHOME"

ensure_key() {
  mkdir -p "$GNUPGHOME"
  chmod 700 "$GNUPGHOME"
  if gpg --list-secret-keys "$SOLVIONYX_REPO_KEY_EMAIL" >/dev/null 2>&1; then
    return 0
  fi
  log "no signing key in $GNUPGHOME -- generating one"
  # No passphrase: this key is used by an automated publish step, and a
  # passphrase that has to be supplied non-interactively is a passphrase
  # stored next to the key. The protection here is the 0700 directory and
  # the fact that the key never leaves the publishing machine.
  gpg --batch --quiet --gen-key <<EOF
%no-protection
Key-Type: eddsa
Key-Curve: ed25519
Key-Usage: sign
Name-Real: $SOLVIONYX_REPO_KEY_NAME
Name-Email: $SOLVIONYX_REPO_KEY_EMAIL
Expire-Date: 0
%commit
EOF
  log "generated:"
  gpg --list-keys --with-colons "$SOLVIONYX_REPO_KEY_EMAIL" |
    awk -F: '/^fpr:/ { print "       fingerprint " $10; exit }'
}

export_key() {
  ensure_key
  mkdir -p "$KEY_DIR"
  # --export, NOT --export-secret-keys. The difference is the entire security
  # model of this file.
  gpg --export "$SOLVIONYX_REPO_KEY_EMAIL" > "$KEY_DIR/solvionyx-archive-keyring.gpg"
  chmod 644 "$KEY_DIR/solvionyx-archive-keyring.gpg"

  # A public OpenPGP key block starts 0x98/0x99 (public-key packet). A SECRET
  # key block starts 0x95/0x94. Refuse to leave a secret key here even if the
  # command above is ever changed by accident.
  if head -c 1 "$KEY_DIR/solvionyx-archive-keyring.gpg" |
       od -An -tx1 | grep -qiE '9[45]'; then
    rm -f "$KEY_DIR/solvionyx-archive-keyring.gpg"
    fail "refusing to write what looks like a SECRET key into the repository"
  fi
  log "public key exported to packaging/keys/solvionyx-archive-keyring.gpg"
}

build_repo() {
  [ -d "$DEB_DIR" ] || fail "no packages in $DEB_DIR -- run build-packages.sh first"
  ls "$DEB_DIR"/*.deb >/dev/null 2>&1 || fail "no .deb files in $DEB_DIR"

  rm -rf "$REPO_DIR"
  mkdir -p "$REPO_DIR/$POOL" "$REPO_DIR/$DIST/$SOLVIONYX_REPO_COMPONENT/binary-amd64"
  cp "$DEB_DIR"/*.deb "$REPO_DIR/$POOL/"

  ( cd "$REPO_DIR"
    apt-ftparchive packages "$POOL" \
      > "$DIST/$SOLVIONYX_REPO_COMPONENT/binary-amd64/Packages"
    gzip -9c "$DIST/$SOLVIONYX_REPO_COMPONENT/binary-amd64/Packages" \
      > "$DIST/$SOLVIONYX_REPO_COMPONENT/binary-amd64/Packages.gz"

    # Write Release OUTSIDE the directory being scanned, then move it in.
    # `apt-ftparchive release "$DIST" > "$DIST/Release"` creates the output
    # file before the scan begins, so Release ends up listed in its own
    # checksum tables. Debian's own Release files never do that, and a file
    # that claims a hash for itself is at best confusing to anyone debugging
    # a mismatch later.
    apt-ftparchive \
      -o APT::FTPArchive::Release::Origin=Solvionyx \
      -o APT::FTPArchive::Release::Label=Solvionyx \
      -o APT::FTPArchive::Release::Suite="$SOLVIONYX_REPO_SUITE" \
      -o APT::FTPArchive::Release::Codename="$SOLVIONYX_REPO_SUITE" \
      -o APT::FTPArchive::Release::Architectures=amd64 \
      -o APT::FTPArchive::Release::Components="$SOLVIONYX_REPO_COMPONENT" \
      -o APT::FTPArchive::Release::Description="Solvionyx OS packages" \
      release "$DIST" > "$REPO_DIR/.Release.tmp"
    mv "$REPO_DIR/.Release.tmp" "$DIST/Release"
  )

  ensure_key
  rm -f "$REPO_DIR/$DIST/InRelease" "$REPO_DIR/$DIST/Release.gpg"
  gpg --batch --yes --default-key "$SOLVIONYX_REPO_KEY_EMAIL" \
      --clearsign -o "$REPO_DIR/$DIST/InRelease" "$REPO_DIR/$DIST/Release"
  gpg --batch --yes --default-key "$SOLVIONYX_REPO_KEY_EMAIL" \
      -abs -o "$REPO_DIR/$DIST/Release.gpg" "$REPO_DIR/$DIST/Release"

  log "repository built at $REPO_DIR"
  log "  $(ls "$REPO_DIR/$POOL" | wc -l | tr -d ' ') package(s), suite $SOLVIONYX_REPO_SUITE"
}

publish() {
  command -v rsync >/dev/null 2>&1 || fail "rsync not found"
  [ -d "$REPO_DIR" ] || fail "nothing built -- run with --local first"

  log "publishing to $SOLVIONYX_REPO_SSH:$SOLVIONYX_REPO_PATH"
  # --delay-updates so the indices never describe packages that have not
  # landed yet: a client that fetches mid-sync would otherwise get a Packages
  # file referencing a .deb that 404s.
  # SOLVIONYX_REPO_SSH, not _HOST: this is an SSH destination, and the DNS
  # name is not one. `rsync ... solviony.com:` connects as the local user with
  # no key and fails.
  rsync -a --delete --delay-updates \
    "$REPO_DIR/" "$SOLVIONYX_REPO_SSH:$SOLVIONYX_REPO_PATH/"
  log "published. Clients will see version $SOLVIONYX_VERSION on their next check."

  # FIRST PUBLISH NEEDS A SECOND PASS, and it is not obvious why.
  #
  # build-packages.sh probes the repository before writing solvionyx.sources
  # and ships it with `Enabled: no` when nothing answers -- because an apt
  # source whose Release file 404s makes every apt-get update on the machine
  # fail, not merely do nothing. Before the first publish there is by
  # definition nothing to answer, so the keyring package in this very upload
  # carries a disabled source.
  local release_url="$SOLVIONYX_REPO_URL/dists/$SOLVIONYX_REPO_SUITE/Release"
  if curl -fsS --max-time 20 -o /dev/null "$release_url" 2>/dev/null; then
    if dpkg-deb -f "$DEB_DIR"/solvionyx-keyring_*.deb Package >/dev/null 2>&1 &&
       dpkg-deb --fsys-tarfile "$DEB_DIR"/solvionyx-keyring_*.deb 2>/dev/null |
         tar -xO ./etc/apt/sources.list.d/solvionyx.sources 2>/dev/null |
         grep -q '^Enabled: no'; then
      log ""
      log "ACTION REQUIRED -- the repository is live now, but the keyring package"
      log "you just published still carries a DISABLED apt source (it was built"
      log "before this URL answered). Run these two, in this order:"
      log ""
      log "    bash packaging/build-packages.sh solvionyx-keyring"
      log "    bash packaging/publish-repo.sh"
      log ""
      log "After that, images and machines that install solvionyx-keyring get an"
      log "enabled source and updates begin flowing."
    fi
  else
    log ""
    log "WARNING: $release_url still does not answer after publishing."
    log "         Check the web server actually serves $SOLVIONYX_REPO_PATH at"
    log "         $SOLVIONYX_REPO_URL before rebuilding the keyring package."
  fi
}

case "${1:-}" in
  --export-key) export_key ;;
  --local)      export_key; build_repo ;;
  "")           export_key; build_repo; publish ;;
  *)            fail "usage: $0 [--export-key|--local]" ;;
esac
