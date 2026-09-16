#!/usr/bin/env python3
"""Fail if Solvy's Cloud request path uses the wrong credential.

solviony.com and cloud.solviony.com issue DIFFERENT tokens:

    Session().token()          OAuth access token from solviony.com  (a JWT)
    Session().cloud_token()    Sanctum token from cloud.solviony.com (id|hash)

Every `auth:sanctum` route on Cloud rejects the first one with 401.
`query_solviony()` sent it anyway, so every Solvy message failed, and the
failure surfaced as "Solvy's cloud service could not be reached -- it may not
be available in your region yet". Confident, specific, and nothing to do with
the actual problem.

A grep for `Session().token()` CANNOT express this: `_solviony_available()`
in the same file calls exactly that, correctly, to ask "is the user signed
in at all". So this walks the AST and checks the ONE function that builds the
Cloud request, which is what the rule is actually about.
"""

import ast
import sys

TARGET = "query_solviony"
FORBIDDEN = "token"
REQUIRED = "ensure_cloud_token"


def check(path: str) -> int:
    tree = ast.parse(open(path, encoding="utf-8").read(), filename=path)

    for node in ast.walk(tree):
        if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            continue
        if node.name != TARGET:
            continue

        calls = {c.func.attr for c in ast.walk(node)
                 if isinstance(c, ast.Call) and isinstance(c.func, ast.Attribute)}

        if FORBIDDEN in calls and REQUIRED not in calls:
            print(f"  FAIL  {path}:{node.lineno} {TARGET}() calls .{FORBIDDEN}() -- "
                  f"cloud.solviony.com 401s the Solviony ID token. "
                  f"Use .{REQUIRED}().")
            return 1
        if REQUIRED not in calls:
            print(f"  FAIL  {path}:{node.lineno} {TARGET}() never calls "
                  f".{REQUIRED}(); it cannot be authenticating to Cloud.")
            return 1

        print(f"  ok    {path}:{node.lineno} {TARGET}() uses .{REQUIRED}()")
        return 0

    print(f"  FAIL  {path}: no {TARGET}() found -- this check has gone stale")
    return 1


if __name__ == "__main__":
    paths = sys.argv[1:] or ["solviony-ai/ai_service.py"]
    sys.exit(1 if sum(check(p) for p in paths) else 0)
