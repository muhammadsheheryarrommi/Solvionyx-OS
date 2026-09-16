"""`solviony-id` command-line entry point.

Two consumers, per the brief:
  - Milestone 2's own Settings panel: `solviony-id status --json`
  - Milestone 4 (Labs/Store): `solviony-id token`
"""

from __future__ import annotations

import argparse
import json
import sys

from solviony_id import doctor
from solviony_id.session import Session


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="solviony-id")
    sub = parser.add_subparsers(dest="command", required=True)

    status_cmd = sub.add_parser("status", help="show sign-in status")
    status_cmd.add_argument("--json", action="store_true", help="machine-readable output")

    sub.add_parser("token", help="print the current access token (for other tools to consume)")
    sub.add_parser("logout", help="clear local sign-in state (local only -- see docs)")

    doctor_cmd = sub.add_parser(
        "doctor", help="diagnose why a sign-in is not being remembered")
    doctor_cmd.add_argument("--json", action="store_true", help="machine-readable output")
    doctor_cmd.add_argument(
        "--repair", action="store_true",
        help="move an unusable login keyring aside so a fresh one is created at next login")

    args = parser.parse_args(argv)

    # doctor runs before Session() on purpose: it has to work on exactly the
    # machines where the rest of this does not.
    if args.command == "doctor":
        return doctor.run(as_json=args.json, do_repair=args.repair)

    session = Session()

    if args.command == "status":
        data = session.status()
        if args.json:
            print(json.dumps(data))
        else:
            if data["authenticated"]:
                print(f"Signed in as {data['name']} <{data['email']}>")
                print(f"Cloud connected: {'yes' if data['cloud_connected'] else 'no'}")
            else:
                print("Not signed in.")
            if not data["secure_storage"]:
                print("Warning: secure storage (keyring) is not reachable.", file=sys.stderr)
            elif not data.get("durable_storage", True):
                # Readable but not durable: the sign-in works right now and is
                # gone at logout. Saying nothing here is how this went
                # unnoticed through three sign-ins.
                print("Warning: this sign-in will NOT survive logout -- no durable "
                      "keyring is unlocked. Run: solviony-id doctor", file=sys.stderr)
        return 0

    if args.command == "token":
        token = session.token()
        if token is None:
            print("Not signed in.", file=sys.stderr)
            return 1
        print(token)
        return 0

    if args.command == "logout":
        session.logout()
        print("Signed out on this device. This does not revoke the token server-side "
              "(Solviony ID has no revocation endpoint yet) -- it will remain valid "
              "until it naturally expires.")
        return 0

    return 1  # unreachable -- argparse's required=True already enforces a valid command


if __name__ == "__main__":
    sys.exit(main())
