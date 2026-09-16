"""`solviony-cloud` -- Solviony Cloud Drive from the terminal.

Exists for the same reason `solviony-id doctor` does: when the Files
integration misbehaves, the first question is always "is it the app or the
API", and answering that should not require a desktop session.
"""

from __future__ import annotations

import argparse
import json
import sys

from solviony_cloud.client import CloudClient, CloudError, NotSignedIn


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="solviony-cloud")
    sub = parser.add_subparsers(dest="command", required=True)

    ls = sub.add_parser("ls", help="list a folder (omit ID for the root)")
    ls.add_argument("folder_id", nargs="?", type=int)
    ls.add_argument("--json", action="store_true")

    find = sub.add_parser("search", help="search the drive")
    find.add_argument("query")
    find.add_argument("--json", action="store_true")

    get = sub.add_parser("get", help="download a file by uuid")
    get.add_argument("uuid")
    get.add_argument("dest")

    sub.add_parser("whoami", help="show the workspace this token reaches")

    args = parser.parse_args(argv)
    client = CloudClient()

    try:
        if args.command == "ls":
            result = client.list_folder(args.folder_id)
            if args.json:
                print(json.dumps([e.raw for e in result["entries"]], indent=2))
            else:
                ws = result["workspace"].get("name", "?")
                print(f"{ws}  ({len(result['entries'])} items)\n")
                for e in result["entries"]:
                    kind = "dir " if e.is_dir else "file"
                    # The integer id is what navigates; print it, since that is
                    # the argument the next `ls` takes.
                    ident = f"id={e.id}" if e.is_dir else f"uuid={e.uuid}"
                    print(f"  {kind} {e.name[:44]:<44} {e.display_size:>10}  {ident}")
            return 0

        if args.command == "search":
            entries = client.search(args.query)
            if args.json:
                print(json.dumps([e.raw for e in entries], indent=2))
            else:
                for e in entries:
                    print(f"  {'dir ' if e.is_dir else 'file'} {e.name}")
                if not entries:
                    print("  no matches")
            return 0

        if args.command == "get":
            print(client.download(args.uuid, args.dest))
            return 0

        if args.command == "whoami":
            result = client.list_folder()
            print(json.dumps(result["workspace"], indent=2))
            return 0

    except NotSignedIn as exc:
        print(f"Not signed in to Solviony Cloud: {exc}", file=sys.stderr)
        print("Run: solviony-id status", file=sys.stderr)
        return 2
    except CloudError as exc:
        print(f"Solviony Cloud error: {exc}", file=sys.stderr)
        return 1

    return 1


if __name__ == "__main__":
    sys.exit(main())
