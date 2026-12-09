"""The rollback watch step: ask edged to judge a fresh promotion's
first 24 hours, on a schedule.

Design doc s.6: "Automatic rollback if live false-alarm rate regresses
in the first 24 h." The judgement itself lives on the server — it owns
the operator verdicts the rate is computed from, the baseline recorded
at promotion, and the deploy pointer — so this step is deliberately
thin: one authenticated POST to ``/api/v1/edge/learning/rollback-check``
and the answer printed verbatim. The server rolls the model back in
the same call when the rate regressed beyond the configured margin,
audit-logs the transition, and otherwise reports why not (watch not
open, window expired, too few verdicts, no regression). Running this
step when no promotion is being watched is a harmless no-op, which is
what makes it safe to schedule unconditionally.

CLI:
    python -m worker.learning.rollback_watch \
        --api-base http://127.0.0.1:8080 --token "$WORKER_TOKEN"

Exit codes: 0 whenever the check was performed (rolled back or not —
both are the watch working), 1 on transport/configuration errors.
"""

import argparse
import json
import logging
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
from typing import Callable, Optional, Sequence

log = logging.getLogger(__name__)

#: The rollback-check path, registered in the backend behind
#: ``workerAuthMiddleware``.
ROLLBACK_CHECK_PATH = "/api/v1/edge/learning/rollback-check"


def _post_json(url: str, token: str, payload: dict, timeout: float = 10) -> dict:
    """POST and parse the JSON answer (worker.edge_http's http_post
    discards the body; the watch's answer is the body). Scheme
    discipline matches edge_http: only http/https carries the token."""
    from worker.edge_http import EdgeHTTPError

    if urllib.parse.urlparse(url).scheme not in ("http", "https"):
        raise ValueError("edged URL must start with http:// or https://")
    req = urllib.request.Request(
        url, data=json.dumps(payload).encode(), method="POST",
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:  # nosec B310 - scheme checked above
            return json.loads(r.read().decode())
    except urllib.error.HTTPError as e:
        raise EdgeHTTPError(e.code, url) from e


def run_rollback_check(base_url: str, token: str,
                       post: Callable[[str, str, dict], dict] = _post_json) -> dict:
    """Perform one rollback check and return edged's answer unchanged."""
    if not base_url or not token:
        raise ValueError("an edged base URL and a worker token are required")
    return post(base_url.rstrip("/") + ROLLBACK_CHECK_PATH, token, {})


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        prog="rollback_watch",
        description="Run one rollback check against edged (see module docstring).",
    )
    parser.add_argument("--api-base", default=os.getenv("EDGED_HTTP_ADDR", ""))
    parser.add_argument("--token", default=os.getenv("EDGE_SERVICE_TOKEN") or os.getenv("WORKER_TOKEN", ""))
    args = parser.parse_args(argv)
    try:
        answer = run_rollback_check(args.api_base, args.token)
    except Exception as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    print(json.dumps(answer, indent=1))
    if answer.get("rolled_back"):
        log.warning("rollback watch reverted the production model: %s", answer.get("reason"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
