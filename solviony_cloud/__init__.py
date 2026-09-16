"""Solviony Cloud client for Solvionyx OS.

Talks to the token-authenticated /api/v1/ namespace on cloud.solviony.com,
authenticating with the Sanctum token solviony_id already holds in the user's
keyring. See docs/server-fixes/cloud-drive-api/README.md for why that
namespace had to exist before any of this could work: everything under
/api/drive, /api/files and /api/folders is session-authenticated and belongs
to the Cloud website, not to us.
"""

from solviony_cloud.client import (  # noqa: F401
    CloudClient,
    CloudError,
    NotSignedIn,
    Entry,
)
