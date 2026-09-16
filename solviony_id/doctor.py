"""`solviony-id doctor` -- why sign-in is not sticking.

WHY THIS EXISTS. A user signed in three times. The server issued three
access tokens, none revoked. Solvy reported configured=False every time.
Nothing in any log said anything was wrong, because from the daemon's point
of view nothing was: it wrote the token to a collection that accepted it.

That collection was the Secret Service's in-memory `session` collection,
which is discarded at logout. The machine's on-disk login keyring had been
created before the account password was changed, so PAM could no longer
unlock it, and gnome-keyring registered no durable collection at all:

    gnome-keyring-daemon: couldn't initialize slot with master password:
                          The password or PIN is incorrect

Finding that took an hour of SSH and a hand-written secretstorage probe.
It should take one command, on the user's own machine, with no SSH at all.
"""

from __future__ import annotations

import json
import os
import time

from solviony_id import keyring_store

KEYRING_DIR = os.path.join(
    os.environ.get("XDG_DATA_HOME") or os.path.expanduser("~/.local/share"),
    "keyrings",
)
LOGIN_KEYRING = os.path.join(KEYRING_DIR, "login.keyring")


MASK_PATHS = (
    "/etc/systemd/user/{unit}",
    os.path.join(os.environ.get("XDG_CONFIG_HOME")
                 or os.path.expanduser("~/.config"), "systemd/user/{unit}"),
)
KEYRING_UNITS = ("gnome-keyring-daemon.socket", "gnome-keyring-daemon.service")


def _keyring_units_masked() -> bool:
    """Are gnome-keyring's systemd user units masked.

    They must be. Debian starts the daemon from PAM *and* from systemd, and
    only PAM has the login password. Whichever wins claims
    org.freedesktop.secrets; when the systemd one wins, the Secret Service is
    served by a daemon that can never unlock anything, and the login
    collection simply never appears -- while PAM's daemon sits alongside it
    logging "another secret service is running".

    A mask is a symlink to /dev/null, either system-wide (/etc/systemd/user,
    what `systemctl --global mask` writes and what solvionyx-defaults ships)
    or per-user (~/.config/systemd/user, `systemctl --user mask`).
    """
    for unit in KEYRING_UNITS:
        if not any(os.path.realpath(t.format(unit=unit)) == "/dev/null"
                   for t in MASK_PATHS):
            return False
    return True


def diagnose() -> dict:
    """The report, plus a plain-language verdict and a suggested repair."""
    report = keyring_store.describe()
    report["login_keyring_file"] = LOGIN_KEYRING
    report["login_keyring_present"] = os.path.exists(LOGIN_KEYRING)
    report["keyring_units_masked"] = _keyring_units_masked()

    if not report["secretstorage"]:
        report["verdict"] = "python3-secretstorage is missing"
        report["repair"] = "sudo apt install python3-secretstorage"
    elif not report["bus"]:
        report["verdict"] = "no D-Bus session bus -- run this from a desktop session"
        report["repair"] = None
    elif report["durable_unlocked"]:
        report["verdict"] = "healthy -- a keyring that survives logout is unlocked"
        report["repair"] = None
    elif not report["keyring_units_masked"]:
        # Checked BEFORE the stale-password case because its repair is
        # non-destructive: nothing is renamed and no secrets are lost.
        report["verdict"] = (
            "gnome-keyring's systemd user units are not masked. Debian starts "
            "the keyring daemon from PAM and from systemd at the same time, "
            "and only PAM has your login password -- so if the systemd one "
            "wins the race it serves the Secret Service without ever being "
            "able to unlock anything, and the login keyring never registers "
            "even though PAM unlocked it correctly."
        )
        report["repair"] = (
            "sudo apt install --reinstall solvionyx-defaults, "
            "then log out and back in")
    elif report["login_keyring_present"]:
        # A keyring that exists and genuinely will not open.
        report["verdict"] = (
            "the login keyring exists but will not unlock, so there is nowhere "
            "to store a sign-in that survives logout. This happens when the "
            "account password is changed by a means that bypasses PAM "
            "(usermod, chpasswd, editing /etc/shadow): the keyring keeps its "
            "old password and nothing re-keys it."
        )
        report["repair"] = (
            "solviony-id doctor --repair   (from a text console, with the "
            "desktop logged out -- run it to see why)"
            if _keyring_daemon_running() else "solviony-id doctor --repair")
    else:
        report["verdict"] = (
            "no durable keyring exists yet -- signing in will create one"
        )
        report["repair"] = None

    report["healthy"] = report.get("durable_unlocked", False)
    return report


def _keyring_daemon_running() -> bool:
    """Is gnome-keyring-daemon live in this session.

    Its control socket is the honest marker. `pgrep` is not: the daemon is
    started by PAM and by a systemd user unit, and on the install where this
    was diagnosed `ps` showed no command for the process that owned
    org.freedesktop.secrets.
    """
    runtime = os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}"
    return os.path.exists(os.path.join(runtime, "keyring", "control"))


REWRITE_WARNING = """The keyring daemon is running, and it holds the unusable keyring in memory.
Renaming the file now does nothing: the daemon writes it straight back, with
the same password it could not use in the first place. (If you have already
run --repair, that is what happened -- look for a .unusable-* file beside it.)

The file has to be moved with no desktop session running. Either:

  A. If you remember the password you used BEFORE the account password was
     changed, nothing needs to be moved at all. Open "Passwords and Keys",
     right-click the Login keyring, choose Change Password, enter the old
     password, and set it to your current login password. This keeps
     everything the keyring holds -- saved Wi-Fi, Online Accounts.

  B. Otherwise:
       1. Log out of the desktop -- log out, not lock.
       2. At the login screen press Ctrl+Alt+F3 for a text console.
       3. Log in there and run:  solviony-id doctor --repair
       4. Press Ctrl+Alt+F1 to go back, and log in normally.
     A new keyring is created, keyed to your current password. Anything the
     old one held was already unreadable and will need re-entering."""


def repair() -> tuple[bool, str]:
    """Move the unusable login keyring aside. NEVER deletes it.

    gnome-keyring creates a fresh login keyring, keyed to the current
    password, the next time PAM logs the user in. Renaming rather than
    deleting means a keyring that turns out to have been openable after all
    -- with a password the user later remembers -- is still there.

    REFUSES while the keyring daemon is running, because the rename provably
    does not take: verified on a real install, where the daemon rewrote
    login.keyring from memory within the same second, producing a brand new
    file keyed to the same password nobody has. Refusing is better than
    appearing to succeed and leaving two dead keyrings behind.
    """
    if keyring_store.can_store():
        return False, "Nothing to repair: a durable keyring is already unlocked."
    if not os.path.exists(LOGIN_KEYRING):
        return False, f"Nothing to repair: {LOGIN_KEYRING} does not exist."
    if _keyring_daemon_running():
        return False, REWRITE_WARNING

    backup = f"{LOGIN_KEYRING}.unusable-{time.strftime('%Y%m%d-%H%M%S')}"
    try:
        os.rename(LOGIN_KEYRING, backup)
    except OSError as exc:
        return False, f"Could not move the keyring aside: {exc}"

    if os.path.exists(LOGIN_KEYRING):
        # Belt and braces: a daemon we failed to detect got there anyway.
        return False, REWRITE_WARNING

    return True, (
        f"Moved the unusable keyring to:\n  {backup}\n\n"
        "It was not deleted. Log back in to the desktop and a new login "
        "keyring will be created with your current password. Then sign in "
        "again from Settings, or check with: solviony-id doctor\n\n"
        "Anything the old keyring held (saved Wi-Fi passwords, Online "
        "Accounts tokens) was already unreadable and will need re-entering."
    )


def run(as_json: bool = False, do_repair: bool = False) -> int:
    if do_repair:
        ok, message = repair()
        print(message)
        return 0 if ok else 1

    report = diagnose()
    if as_json:
        print(json.dumps(report, indent=2))
        return 0 if report["healthy"] else 1

    print("Solviony ID -- secure storage check\n")
    for entry in report["collections"]:
        if not entry["present"]:
            state = "absent"
        elif entry.get("error"):
            state = f"unusable ({entry['error']})"
        elif entry.get("ephemeral"):
            state = "present, IN MEMORY ONLY (lost at logout)"
        else:
            state = "present, " + ("locked" if entry.get("locked") else "unlocked")
        print(f"  {entry['path'].rsplit('/', 1)[-1]:<8} {state}")

    print(f"\n  login keyring file: "
          f"{'present' if report['login_keyring_present'] else 'absent'}"
          f"  ({report['login_keyring_file']})")
    print(f"  keyring units masked:    "
          f"{'yes' if report['keyring_units_masked'] else 'NO (PAM may lose the race)'}")
    print(f"  can read stored sign-in: {'yes' if report['readable'] else 'no'}")
    print(f"  can store durably:       {'yes' if report['durable_unlocked'] else 'NO'}")
    print(f"  signed in:               {'yes' if report['has_session'] else 'no'}")
    print(f"\n{report['verdict']}")
    if report["repair"]:
        print(f"\nTo fix:  {report['repair']}")
    return 0 if report["healthy"] else 1
