"""Background token-refresh agent -- runs as a systemd user unit
(see systemd/solviony-id-agent.service). This is "the agent" Milestone 2
Task 4 refers to: it handles refresh so nothing else has to. status()
and token() (session.py) only ever read what this has already stored.
"""

from __future__ import annotations

import logging
import time

from solviony_id.session import Session

log = logging.getLogger("solviony-id-agent")

CHECK_INTERVAL_SECONDS = 900  # 15 min -- frequent enough that
# REFRESH_MARGIN_SECONDS (1 hour, see constants.py) is never at risk of
# being missed between checks, infrequent enough not to matter for battery.


def run_forever() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    session = Session()
    log.info("solviony-id-agent starting, checking every %ds", CHECK_INTERVAL_SECONDS)
    while True:
        try:
            ok = session.refresh_if_needed()
            if not ok:
                log.warning("token refresh failed this cycle -- will retry next cycle")
        except Exception:  # noqa: BLE001 -- a background agent must never
            # exit on an unexpected error; log it and keep trying on the
            # next cycle rather than crash-looping systemd.
            log.exception("unexpected error during refresh check")
        time.sleep(CHECK_INTERVAL_SECONDS)


if __name__ == "__main__":
    run_forever()
