# Single source of the Solvionyx package version.
#
# Date-based, with a build counter, because apt's only question about an
# upgrade is "is the new version greater than the installed one" and a
# date orders correctly forever without anyone maintaining a changelog
# number. 2026.09.15.1 < 2026.09.15.2 < 2026.09.16.23, by dpkg's own
# comparison rules (verified with `dpkg --compare-versions`).
#
# BUMP THE COUNTER FOR EVERY PUBLISH ON THE SAME DAY. Publishing twice with
# the same version means the second one never reaches anybody: apt sees an
# equal version and does nothing, with no error to notice.
SOLVIONYX_VERSION="${SOLVIONYX_VERSION:-2026.09.16.23}"

# TWO DIFFERENT THINGS, and conflating them cost a failed release run.
#
# SOLVIONYX_REPO_SSH is an SSH DESTINATION -- an alias in ~/.ssh/config that
# carries the user and key. SOLVIONYX_REPO_HOST is the DNS name that appears
# in URLs. They happen to describe the same machine and are not
# interchangeable: `ssh solviony.com` connects as the local user with no key
# and fails, while `ssh solviony` is the configured alias that works.
SOLVIONYX_REPO_SSH="${SOLVIONYX_REPO_SSH:-solviony}"
SOLVIONYX_REPO_HOST="${SOLVIONYX_REPO_HOST:-solviony.com}"
SOLVIONYX_REPO_URL="${SOLVIONYX_REPO_URL:-https://solviony.com/os}"
SOLVIONYX_REPO_SUITE="${SOLVIONYX_REPO_SUITE:-aurora}"
SOLVIONYX_REPO_COMPONENT="${SOLVIONYX_REPO_COMPONENT:-main}"

# The publish host's filesystem path for the repo root.
SOLVIONYX_REPO_PATH="${SOLVIONYX_REPO_PATH:-/var/www/vhosts/solviony.com/httpdocs/public/os}"

# Where the repo signing key lives ON THE PUBLISHING MACHINE. Never in this
# repository -- see CLAUDE.md Hard Rule 1. publish-repo.sh creates it on first
# use if it is absent and prints the fingerprint.
SOLVIONYX_REPO_GNUPGHOME="${SOLVIONYX_REPO_GNUPGHOME:-$HOME/.solvionyx-repo-gnupg}"
SOLVIONYX_REPO_KEY_NAME="${SOLVIONYX_REPO_KEY_NAME:-Solvionyx OS Archive Signing Key}"
SOLVIONYX_REPO_KEY_EMAIL="${SOLVIONYX_REPO_KEY_EMAIL:-archive@solviony.com}"
