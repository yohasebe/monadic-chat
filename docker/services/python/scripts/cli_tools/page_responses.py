"""
Every answer a browser session received (documents, frames, scripts,
fetches, redirects, WebSocket handshakes) and the address it came from, for
the Monadic server to judge: printed as one line on stderr (REPORT_PREFIX,
then JSON). The browser's performance log is read once, after the page has
been read; a log that cannot be read is reported as null. An answer that
came from no address (the cache, a service worker) is listed with an empty
address.
"""

import json
import sys

import requests

REPORT_PREFIX = "MONADIC_RESPONSES "
WEBDRIVER_URL = "http://selenium_service:4444"


def enable(options):
    """Asks the browser to keep its network events (the performance log)."""
    options.set_capability("goog:loggingPrefs", {"performance": "ALL"})


def responses(session_id):
    """[{url, address}] of each answer the session received, or None."""
    try:
        r = requests.post(f"{WEBDRIVER_URL}/session/{session_id}/se/log",
                          json={"type": "performance"}, timeout=10)
        entries = r.json().get("value") if r.status_code == 200 else None
    except Exception:
        return None
    if not isinstance(entries, list):
        return None
    found = []
    sockets = {}
    for entry in entries:
        try:
            message = json.loads(entry["message"])["message"]
        except Exception:
            return None
        method = message.get("method")
        params = message.get("params") or {}
        answer = None
        if method == "Network.responseReceived":
            answer = params.get("response")
        elif method == "Network.requestWillBeSent":
            answer = params.get("redirectResponse")
        elif method == "Network.webSocketCreated":
            sockets[params.get("requestId")] = params.get("url", "")
        elif method == "Network.webSocketHandshakeResponseReceived":
            answer = {"url": sockets.get(params.get("requestId"), ""),
                      "remoteIPAddress": (params.get("response") or {}).get("remoteIPAddress", "")}
        if isinstance(answer, dict):
            found.append({"url": answer.get("url") or "", "address": answer.get("remoteIPAddress") or ""})
    return found


def report(session_id):
    """Prints the answers of the session on stderr."""
    print(REPORT_PREFIX + json.dumps({"responses": responses(session_id)}), file=sys.stderr, flush=True)
