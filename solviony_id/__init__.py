"""Solviony ID client for Solvionyx OS.

OAuth 2.0 Device Authorization Grant against https://solviony.com, plus the
Solviony Cloud token exchange -- see docs/integration-guide.md for the full,
verified API surface this implements against.

Public device client: CLIENT_ID is not sensitive and ships in every install
identically. There is deliberately no client_secret anywhere in this
package -- see CLAUDE.md Hard Rule 3 for why a distributed OS cannot hold
one meaningfully.
"""

from solviony_id.session import LoginResult, Session

__all__ = ["Session", "LoginResult"]
