#!/usr/bin/env python3
"""
Interactive Web Navigator - W3C WebDriver HTTP API client
Controls a Chrome browser via Selenium Grid for interactive web browsing.
Supports both headless (default) and non-headless modes.
Session ID is persisted to allow multiple tool calls to share the same browser session.
"""

import argparse
import base64
import json
import os
import time

import requests

import browser_display

# Import trim utility (available alongside this script in cli_tools/)
try:
    from screenshot_utils import trim_screenshot
except ImportError:
    trim_screenshot = None

WEBDRIVER_URL = "http://selenium_service:4444"
# Where screenshots and saved SVGs go: the folder the Monadic server names for
# the chat (MONADIC_OUTPUT_DIR), never the top of the shared folder. Without
# one (a manual run), a folder of the container's own.
SCREENSHOT_DIR = os.environ.get("MONADIC_OUTPUT_DIR") or "/tmp/monadic-browser"
# The browser session of a manual run (not --managed); kept in the container.
SESSION_FILE = "/tmp/monadic-browser/.browser_session_id"
VIEWPORT_WIDTH = 1280
VIEWPORT_HEIGHT = 900
# The WebDriver session the caller says this browser is (the Monadic server
# keeps it for the chat that owns the browser). Without one, the session file.
REQUESTED_SESSION = None
# Managed by the Monadic server (--managed): the session file is never read,
# written or removed; the server names every session.
MANAGED = False


def _wd(path, method="GET", body=None, timeout=30):
    """Send a request to WebDriver and return parsed JSON."""
    url = f"{WEBDRIVER_URL}{path}"
    headers = {"Content-Type": "application/json"}
    resp = requests.request(method, url, headers=headers,
                            json=body, timeout=timeout)
    if resp.status_code >= 400:
        try:
            err = resp.json()
        except Exception:
            err = resp.text
        return {"error": err, "status": resp.status_code}
    if not resp.text.strip():
        return {}
    return resp.json()


def _session_error(r):
    """What a failed new-session request tells the caller. Every browser
    session in use makes the request wait in Selenium's queue until it times
    out; say so, rather than show WebDriver's text."""
    if "new session request timed out" in json.dumps(r.get("error", "")).lower():
        return ("No browser is free right now: every browser session is in use. "
                "Try again when one of them has finished.")
    return f"Failed to create session: {r['error']}"


def _save_session(session_id):
    """Persist session ID to file."""
    os.makedirs(os.path.dirname(SESSION_FILE), exist_ok=True)
    with open(SESSION_FILE, "w") as f:
        f.write(session_id)


def _error_code(r):
    """WebDriver's error code in a failed reply, or None."""
    err = r.get("error")
    if isinstance(err, dict) and isinstance(err.get("value"), dict):
        return err["value"].get("error")
    return None


def _gone(r):
    """True when WebDriver says the session does not exist (its error code,
    not the HTTP status: an unknown command is a 404 too)."""
    return "error" in r and _error_code(r) == "invalid session id"


def _delete_session(sid):
    """Closes a session. True when it is closed or was already gone."""
    r = _wd(f"/session/{sid}", method="DELETE")
    return "error" not in r or _gone(r)


def _load_session():
    """The session asked for (or the one in the file); None if missing or dead."""
    if REQUESTED_SESSION:
        # Only a session WebDriver says is gone counts as none; another error
        # is left to the action, which reports it.
        r = _wd(f"/session/{REQUESTED_SESSION}/url")
        return None if _gone(r) else REQUESTED_SESSION
    if MANAGED:
        return None
    if not os.path.exists(SESSION_FILE):
        return None
    with open(SESSION_FILE, "r") as f:
        sid = f.read().strip()
    if not sid:
        return None
    # Verify the session is still alive
    r = _wd(f"/session/{sid}/url")
    if "error" in r:
        _clear_session()
        return None
    return sid


def _file_session():
    """The session ID in the file, unchecked; None if there is none."""
    if not os.path.exists(SESSION_FILE):
        return None
    with open(SESSION_FILE, "r") as f:
        return f.read().strip() or None


def _clear_session():
    """Remove persisted session file."""
    if os.path.exists(SESSION_FILE):
        os.remove(SESSION_FILE)


def _take_screenshot(session_id):
    """Take a screenshot and save it to the shared folder. Returns filename."""
    r = _wd(f"/session/{session_id}/screenshot")
    if "error" in r:
        return None
    img_data = base64.b64decode(r["value"])
    timestamp = int(time.time() * 1000)
    filename = f"browser_{timestamp}.png"
    os.makedirs(SCREENSHOT_DIR, exist_ok=True)
    filepath = os.path.join(SCREENSHOT_DIR, filename)
    with open(filepath, "wb") as f:
        f.write(img_data)
    if trim_screenshot:
        trim_screenshot(filepath)
    return filename


def _execute_js(session_id, script, args=None):
    """Execute JavaScript in the browser and return the result."""
    body = {"script": script, "args": args or []}
    r = _wd(f"/session/{session_id}/execute/sync", method="POST", body=body)
    return r


def _get_page_info(session_id):
    """The page's address and title; nothing else of the page is read."""
    url_r = _wd(f"/session/{session_id}/url")
    title_r = _wd(f"/session/{session_id}/title")
    return {"url": url_r.get("value", ""), "title": title_r.get("value", "")}


def action_start(args):
    """Start a new browser session and navigate to URL.
    Supports headless (default) and non-headless modes."""
    # Unmanaged, close the session it replaces (one named, one left in the
    # file). Managed, the server has closed it already.
    if not MANAGED:
        for old_sid in {REQUESTED_SESSION, _file_session()} - {None}:
            _delete_session(old_sid)
        _clear_session()

    headless = getattr(args, 'headless', 'true') == 'true'

    # A visible browser fills the desktop at scale 1 (browser_display.py)
    chrome_args = browser_display.chrome_args(
        visible=not headless, width=VIEWPORT_WIDTH, height=VIEWPORT_HEIGHT, scale=2)

    caps = {
        "capabilities": {
            "alwaysMatch": {
                "browserName": "chrome",
                # Opening an address returns once the page has loaded.
                "pageLoadStrategy": "normal",
                "goog:chromeOptions": {
                    "args": chrome_args
                }
            }
        }
    }

    r = _wd("/session", method="POST", body=caps)
    if "error" in r:
        return {"success": False, "error": _session_error(r)}

    session_id = r["value"]["sessionId"]
    try:
        result = _open_page(session_id, args, headless)
    except Exception as e:
        # The caller never learns of this session: close it here.
        _delete_session(session_id)
        return {"success": False, "error": f"The browser started but the page could not be opened: {e}"}

    if not MANAGED:
        _save_session(session_id)
    return result


def _open_page(session_id, args, headless):
    """Opens the start page in a new session; the start's result."""
    if not headless:
        _wd(f"/session/{session_id}/window/maximize", method="POST", body={})

    result = {"success": True, "session_id": session_id, "headless": headless}

    # Without an address the browser stays on its blank page (the caller
    # opens the address next).
    if args.url:
        r = _wd(f"/session/{session_id}/url", method="POST", body={"url": args.url})
        if "error" in r:
            raise RuntimeError(f"navigation failed: {r['error']}")

        result["page_info"] = _get_page_info(session_id)

    # Only include noVNC URL for non-headless mode
    if not headless:
        result["novnc_url"] = "http://localhost:7900"
        # Where the page is on the desktop the person sees
        result["display"] = browser_display.display_geometry(
            lambda script: _execute_js(session_id, script).get("value"))

    return result


def action_navigate(args):
    """Navigate to a URL in the existing session."""
    session_id = _load_session()
    if not session_id:
        return {"success": False, "error": "No active browser session. Use --action start first."}

    _wd(f"/session/{session_id}/url", method="POST", body={"url": args.url})

    return {"success": True, "page_info": _get_page_info(session_id)}


def action_full_screenshot(args):
    """Take a full-page screenshot. For tall content, captures overlapping tiles."""
    session_id = _load_session()
    if not session_id:
        return {"success": False, "error": "No active browser session. Use --action start first."}

    # Get actual content dimensions
    dims_js = """return {
        w: Math.max(document.documentElement.scrollWidth, document.body.scrollWidth, window.innerWidth),
        h: Math.max(document.documentElement.scrollHeight, document.body.scrollHeight, window.innerHeight)
    }"""
    dims_result = _execute_js(session_id, dims_js)
    dims = dims_result.get("value", {})
    content_w = dims.get("w", VIEWPORT_WIDTH)
    content_h = dims.get("h", VIEWPORT_HEIGHT)

    # Threshold: if content fits in ~1.5 viewports, resize and capture as single image
    # Beyond that, use tiled capture for better Vision API resolution
    max_single_height = int(VIEWPORT_HEIGHT * 1.5)  # 1350px logical

    if content_h <= max_single_height:
        # Single image mode: resize viewport to fit content
        capped_w = min(content_w, 4000)
        capped_h = min(content_h, 4000)
        resize_body = {"width": capped_w + 40, "height": capped_h + 40}
        _wd(f"/session/{session_id}/window/rect", method="POST", body=resize_body)
        time.sleep(1)
        _execute_js(session_id, "window.scrollTo(0, 0)")
        time.sleep(0.5)

        screenshot = _take_screenshot(session_id)

        # Restore viewport
        _wd(f"/session/{session_id}/window/rect", method="POST",
            body={"width": VIEWPORT_WIDTH, "height": VIEWPORT_HEIGHT})

        if not screenshot:
            return {"success": False, "error": "Failed to take screenshot."}

        return {
            "success": True,
            "screenshot": screenshot,
            "tiled": False,
            "dimensions": {"width": content_w, "height": content_h}
        }
    else:
        # Tiled mode: scroll and capture overlapping tiles
        overlap = 100  # pixels of overlap between tiles
        step = VIEWPORT_HEIGHT - overlap
        tiles = []
        pos = 0

        while pos < content_h:
            _execute_js(session_id, f"window.scrollTo(0, {pos})")
            time.sleep(0.5)
            tile = _take_screenshot(session_id)
            if tile:
                tiles.append(tile)
            # Stop if this tile already covers to near the bottom of content
            if pos + VIEWPORT_HEIGHT >= content_h - VIEWPORT_HEIGHT * 0.1:
                break
            pos += step
            # Safety: max 10 tiles
            if len(tiles) >= 10:
                break

        if not tiles:
            return {"success": False, "error": "Failed to capture tiled screenshots."}

        # Scroll back to top
        _execute_js(session_id, "window.scrollTo(0, 0)")

        return {
            "success": True,
            "screenshots": tiles,
            "tiled": True,
            "tile_count": len(tiles),
            "dimensions": {"width": content_w, "height": content_h}
        }


def action_check_render_error(args):
    """Check whether the page rendered a diagram error rather than a real diagram.

    Mermaid (and similar SVG renderers) still emit an <svg> on a parse failure —
    an error graphic (the "bomb" icon) carrying aria-roledescription="error" and
    .error-text / .error-icon nodes. A plain "is there an svg?" check therefore
    treats a failed render as success. This action distinguishes the two so a
    caller can refuse to present an error graphic as a finished diagram.

    Returns {success: True, render_error: bool, error_text: str|None}. success
    here means "the check ran", not "the diagram is fine"; inspect render_error.
    """
    session_id = _load_session()
    if not session_id:
        return {"success": False, "error": "No active browser session. Use --action start first."}

    check_js = """
    var errSvg = document.querySelector('svg[aria-roledescription="error"]');
    var errNode = document.querySelector('.error-icon, .error-text');
    if (!errSvg && !errNode) {
        return {render_error: false, error_text: null};
    }
    var text = '';
    document.querySelectorAll('.error-text, text.error-text').forEach(function(n) {
        if (n.textContent) text += n.textContent.trim() + ' ';
    });
    if (!text) {
        var body = document.body ? document.body.textContent : '';
        text = (body || '').trim().slice(0, 300);
    }
    return {render_error: true, error_text: text.trim() || 'Diagram render error'};
    """
    result = _execute_js(session_id, check_js)
    value = result.get("value") or {}
    return {
        "success": True,
        "render_error": bool(value.get("render_error")),
        "error_text": value.get("error_text"),
    }


# The main text of the page the browser shows, for the user's message box
# (page_text). Fixed: the caller gives only the length; it reads no field's
# value (no input, textarea, select or contenteditable), nothing hidden, no
# link target and nothing of the page's head but its title. Blocks (a
# heading, a paragraph, an item) are lines of plain text with a blank line
# between them, cut at a block boundary at the limit.
PAGE_TEXT_MAX = 50000
PAGE_TEXT_SCRIPT = r"""
(function (limit) {
  var SKIP = 'nav, header, footer, aside, [role="navigation"], [role="banner"], [role="contentinfo"], ' +
    'script, style, noscript, template, svg, canvas, iframe, object, embed, ' +
    'input, textarea, select, option, button, [contenteditable]:not([contenteditable="false"])';
  var BLOCK = /^(ADDRESS|ARTICLE|BLOCKQUOTE|BR|DD|DIV|DL|DT|FIGCAPTION|FIGURE|H[1-6]|HR|LI|MAIN|OL|P|PRE|SECTION|TABLE|TD|TH|TR|UL)$/;
  var root = document.querySelector('main, [role="main"], article') || document.body;
  var blocks = [];
  var size = 0;
  var full = false;
  var line = '';
  function hidden(el) {
    if (el.hidden || el.getAttribute('aria-hidden') === 'true') return true;
    var style = window.getComputedStyle(el);
    return style.display === 'none' || style.visibility === 'hidden';
  }
  function flush() {
    var text = line.replace(/\s+/g, ' ').trim();
    line = '';
    if (!text || full) return;
    var grown = size + (blocks.length ? 2 : 0) + text.length;
    if (grown > limit) {
      full = true;
      return;
    }
    blocks.push(text);
    size = grown;
  }
  function walk(node) {
    if (full) return;
    if (node.nodeType === 3) {
      line += node.nodeValue;
      return;
    }
    if (node.nodeType !== 1 || node.matches(SKIP) || hidden(node)) return;
    var block = BLOCK.test(node.tagName);
    if (block) flush();
    for (var child = node.firstChild; child; child = child.nextSibling) walk(child);
    if (block) flush();
  }
  if (root) walk(root);
  flush();
  return { title: document.title || '', text: blocks.join('\n\n') };
})
"""


def action_page_text(args):
    """The main text of the page the session shows (PAGE_TEXT_SCRIPT), with
    its title and address. Nothing of the page is printed but in the
    result; a failure is a fixed code."""
    limit = max(1, min(args.limit or PAGE_TEXT_MAX, PAGE_TEXT_MAX))
    try:
        session_id = _load_session()
        if not session_id:
            return {"success": False, "error_code": "no_browser"}
        r = _wd(f"/session/{session_id}/execute/sync", method="POST",
                body={"script": "return (" + PAGE_TEXT_SCRIPT + ")(arguments[0]);", "args": [limit]})
        url_r = _wd(f"/session/{session_id}/url")
    except Exception:
        return {"success": False, "error_code": "fetch_failed"}
    value = r.get("value") if isinstance(r, dict) and "error" not in r else None
    if not isinstance(value, dict) or not isinstance(value.get("text"), str):
        return {"success": False, "error_code": "fetch_failed"}
    text = value["text"][:limit]
    title = value.get("title") if isinstance(value.get("title"), str) else ""
    url = url_r.get("value") if isinstance(url_r, dict) and isinstance(url_r.get("value"), str) else ""
    return {"success": True, "title": title, "url": url, "text": text}


def action_status(args):
    """The sessions Selenium holds now and how many it allows."""
    try:
        r = _wd("/status", timeout=5)
    except Exception as e:
        return {"success": False, "error": f"Selenium status unavailable: {e}"}
    if "error" in r:
        return {"success": False, "error": f"Selenium status unavailable: {r['error']}"}
    sessions, max_sessions = [], 0
    for node in (r.get("value") or {}).get("nodes") or []:
        max_sessions += node.get("maxSessions") or 0
        for slot in node.get("slots") or []:
            session = slot.get("session")
            if session and session.get("sessionId"):
                sessions.append(session["sessionId"])
    return {"success": True, "sessions": sessions, "max_sessions": max_sessions}


def action_stop(args):
    """Stop the browser session."""
    session_id = REQUESTED_SESSION if MANAGED else _load_session()
    if not session_id:
        return {"success": True, "message": "No active session to stop."}

    if not _delete_session(session_id):
        return {"success": False, "error": "The browser session could not be closed."}
    if not MANAGED:
        _clear_session()

    return {
        "success": True,
        "message": "Browser session ended."
    }


# The actions, each on one session (start makes one). Any other is refused
# before anything runs (argparse choices).
ACTIONS = {
    "start": action_start,
    "navigate": action_navigate,
    "full_screenshot": action_full_screenshot,
    "check_render_error": action_check_render_error,
    "page_text": action_page_text,
    "status": action_status,
    "stop": action_stop,
}


def parse_args(argv=None):
    parser = argparse.ArgumentParser(description="Interactive Web Navigator")
    parser.add_argument("--action", required=True, choices=list(ACTIONS),
                        help="Action to perform")
    parser.add_argument("--url", help="URL for start/navigate actions")
    parser.add_argument("--headless", choices=["true", "false"], default="true",
                        help="Run browser in headless mode (default: true)")
    parser.add_argument("--session-id",
                        help="WebDriver session to use (unmanaged start: the one to close first)")
    parser.add_argument("--limit", type=int,
                        help="Characters of text at most (page_text)")
    parser.add_argument("--managed", action="store_true",
                        help="Sessions are named by the caller; the session file is not used")
    return parser.parse_args(argv)


def main():
    args = parse_args()
    global REQUESTED_SESSION, MANAGED
    REQUESTED_SESSION = args.session_id
    MANAGED = args.managed

    result = ACTIONS[args.action](args)
    _add_window(args.action, result)
    print(json.dumps(result, ensure_ascii=False))


def _add_window(action, result):
    """Managed, an action on a session reports the window it acts on now,
    whether or not the action succeeded (the server shows that page on the
    work screen); None when it cannot be told."""
    if not MANAGED or action in ("stop", "status", "page_text"):
        return
    sid = result.get("session_id") if action == "start" else REQUESTED_SESSION
    if not sid:
        return
    result["window"] = None
    try:
        r = _wd(f"/session/{sid}/window", timeout=5)
    except Exception:
        return
    if "error" not in r and isinstance(r.get("value"), str):
        result["window"] = r["value"]


if __name__ == "__main__":
    main()
