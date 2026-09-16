"""The Solviony ID step of first boot.

WHY THIS EXISTS AND NOT A ROW IN "ONLINE ACCOUNTS"
-------------------------------------------------
The obvious home for this is gnome-initial-setup's Online Accounts page, next
to Google, Nextcloud and Microsoft. That page cannot be extended from here:
its rows come from GNOME Online Accounts, whose providers are C classes
compiled into libgoa-backend and enumerated at build time -- there is no
provider directory, no .ini format, no D-Bus registration. gnome-initial-setup
itself is the same story: its pages are compiled in, and vendor.conf can only
switch existing ones off. Adding a fourth row would mean patching and
rebuilding both packages for every Debian point release.

So the Solviony ID step runs immediately AFTER that page instead, in the same
first-run sequence, before the Welcome screen -- the nearest place a person
actually experiences as "the part of setup where you connect accounts".

NOT A SECOND SIGN-IN SYSTEM. This runs the same SignInDialog the Welcome
screen and Control Center run, against the same Session, storing the same
token in the same keyring. The only thing it adds is a place in the sequence.

Already signed in -- because the user got here from Welcome, or a previous
run -- and it exits immediately. Welcome's own card reads Session.status()
and shows "Signed in as ..." rather than prompting again, so nobody is asked
twice.
"""

from __future__ import annotations

import sys


def already_signed_in() -> bool:
    """True if this user has a usable token. Never raises, never blocks on
    the network: Session.status() only reads what the background agent has
    already refreshed."""
    try:
        from solviony_id.session import Session
        status = Session().status() or {}
    except Exception:
        return False
    return bool(status.get("authenticated") or status.get("signed_in"))


def main(argv: list[str] | None = None) -> int:
    argv = sys.argv[1:] if argv is None else argv

    # --always is what the app-grid launcher passes. Without it this is the
    # first-boot step, which must stay silent for someone who has already
    # signed in; with it, the dialog opens on demand and can also show the
    # signed-in state, which is what a launcher is for.
    always = "--always" in argv

    if already_signed_in() and not always:
        return 0

    if already_signed_in() and always:
        _show_signed_in()
        return 0

    # --if-needed is the only mode firstboot uses; the bare form is for
    # testing the dialog by hand.
    try:
        from solviony_id.gtk_widgets import run_sign_in_dialog
    except Exception as exc:
        print(f"solviony-id first-run sign-in unavailable: {exc}", file=sys.stderr)
        return 0        # never block first boot on our own optional step

    try:
        run_sign_in_dialog(None)
    except Exception as exc:
        print(f"solviony-id sign-in failed: {exc}", file=sys.stderr)

    # Always 0. Declining to sign in is a normal outcome, and a non-zero exit
    # here would stop the rest of first boot from running.
    return 0


def _show_signed_in() -> None:
    """Tell the user they are already connected, and how to disconnect.

    A launcher that silently does nothing when clicked is indistinguishable
    from a launcher that is broken.
    """
    try:
        import gi
        gi.require_version("Gtk", "3.0")
        from gi.repository import Gtk

        from solviony_id.session import Session
        status = Session().status() or {}
        who = status.get("email") or status.get("name") or "your Solviony account"

        dlg = Gtk.MessageDialog(
            modal=True, message_type=Gtk.MessageType.INFO,
            buttons=Gtk.ButtonsType.CLOSE,
            text="Signed in to Solviony ID")
        dlg.format_secondary_text(
            f"This device is connected as {who}.\n\n"
            "To disconnect it, run:  solviony-id logout")
        dlg.run()
        dlg.destroy()
    except Exception as exc:
        print(f"Signed in to Solviony ID ({exc})", file=sys.stderr)


if __name__ == "__main__":
    raise SystemExit(main())
