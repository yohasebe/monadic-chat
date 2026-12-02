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
import sys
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
    """Get page title, URL, and list of interactive elements."""
    # Get current URL
    url_r = _wd(f"/session/{session_id}/url")
    current_url = url_r.get("value", "")

    # Get page title
    title_r = _wd(f"/session/{session_id}/title")
    title = title_r.get("value", "")

    # Get interactive elements via JavaScript
    js = """
    var selectors = 'a[href], button, input, select, textarea, [role="button"], [onclick]';
    var elems = document.querySelectorAll(selectors);
    var results = [];
    var seen = new Set();
    var vpW = window.innerWidth, vpH = window.innerHeight;
    for (var i = 0; i < elems.length && results.length < 50; i++) {
        var el = elems[i];
        // Skip hidden elements
        var style = window.getComputedStyle(el);
        if (style.display === 'none' || style.visibility === 'hidden' ||
            el.offsetWidth === 0 || el.offsetHeight === 0) continue;

        var tag = el.tagName.toLowerCase();
        var type = el.getAttribute('type') || '';
        // What is typed in a password or another secret field is not read.
        var secret = el.type === 'password' ||
            (el.getAttribute('autocomplete') || '').split(' ').some(function (t) {
                return ['current-password', 'new-password', 'one-time-code', 'cc-number', 'cc-csc'].indexOf(t) >= 0;
            });
        var text = (el.innerText || (secret ? '' : el.value) || el.getAttribute('aria-label') ||
                    el.getAttribute('title') || el.getAttribute('placeholder') || '').trim();
        if (text.length > 80) text = text.substring(0, 80) + '...';
        var href = el.getAttribute('href') || '';
        var ariaLabel = el.getAttribute('aria-label') || '';

        // Detect semantic region by walking up ancestors
        var region = '';
        var ancestor = el;
        for (var r = 0; r < 6 && ancestor; r++) {
            var atag = ancestor.tagName ? ancestor.tagName.toLowerCase() : '';
            if (atag === 'header' || atag === 'nav' || atag === 'main' ||
                atag === 'footer' || atag === 'aside') {
                region = atag;
                break;
            }
            var role = ancestor.getAttribute ? (ancestor.getAttribute('role') || '') : '';
            if (role === 'banner') { region = 'header'; break; }
            if (role === 'navigation') { region = 'nav'; break; }
            if (role === 'main') { region = 'main'; break; }
            if (role === 'contentinfo') { region = 'footer'; break; }
            if (role === 'complementary') { region = 'aside'; break; }
            ancestor = ancestor.parentElement;
        }

        // Check if element is in viewport
        var rect = el.getBoundingClientRect();
        var inViewport = (rect.top < vpH && rect.bottom > 0 &&
                          rect.left < vpW && rect.right > 0);

        // Build CSS selector with priority:
        // id > name > data-testid > aria-label > data-action/data-target/data-toggle > nth-of-type (3-level ancestor)
        var css = '';
        if (el.id) {
            css = '#' + CSS.escape(el.id);
        } else if (el.getAttribute('name')) {
            css = tag + '[name="' + el.getAttribute('name') + '"]';
        } else if (el.getAttribute('data-testid')) {
            css = '[data-testid="' + el.getAttribute('data-testid') + '"]';
        } else if (el.getAttribute('aria-label')) {
            var alVal = el.getAttribute('aria-label').replace(/'/g, "\\'");
            css = tag + "[aria-label='" + alVal + "']";
        } else if (el.getAttribute('data-action')) {
            css = tag + '[data-action="' + el.getAttribute('data-action') + '"]';
        } else if (el.getAttribute('data-target')) {
            css = tag + '[data-target="' + el.getAttribute('data-target') + '"]';
        } else if (el.getAttribute('data-toggle')) {
            css = tag + '[data-toggle="' + el.getAttribute('data-toggle') + '"]';
        } else {
            // Use nth-of-type with up to 3 ancestor levels for uniqueness
            var parts = [];
            var node = el;
            for (var lvl = 0; lvl < 3 && node && node.parentElement; lvl++) {
                var parent = node.parentElement;
                var ntag = node.tagName.toLowerCase();
                var siblings = Array.from(parent.children).filter(function(c) {
                    return c.tagName === node.tagName;
                });
                var idx = siblings.indexOf(node) + 1;
                var seg = ntag + ':nth-of-type(' + idx + ')';
                // Use id or class of ancestor to anchor
                if (parent.id) {
                    parts.unshift(seg);
                    parts.unshift('#' + CSS.escape(parent.id));
                    break;
                }
                parts.unshift(seg);
                node = parent;
            }
            css = parts.join(' > ');
        }

        // Verify selector uniqueness
        if (!css) css = tag;
        try {
            var matches = document.querySelectorAll(css);
            if (matches.length > 1) {
                // Disambiguate by appending nth-of-type from parent
                var p = el.parentElement;
                if (p) {
                    var sibs = Array.from(p.children).filter(function(c) { return c.tagName === el.tagName; });
                    var sidx = sibs.indexOf(el) + 1;
                    css = css + ':nth-of-type(' + sidx + ')';
                }
            }
        } catch(e) { /* ignore selector errors */ }

        // Avoid duplicates
        if (seen.has(css)) continue;
        seen.add(css);

        var obj = {
            tag: tag,
            type: type,
            text: text,
            href: href,
            selector: css
        };
        if (region) obj.region = region;
        if (ariaLabel) obj.aria_label = ariaLabel;
        obj.in_viewport = inViewport;

        results.push(obj);
    }
    return results;
    """
    elements_r = _execute_js(session_id, js)
    elements = elements_r.get("value", [])

    return {
        "url": current_url,
        "title": title,
        "interactive_elements": elements
    }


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

    # Without an address the browser stays on its blank page: nothing to
    # picture (the caller opens the address next).
    if args.url:
        r = _wd(f"/session/{session_id}/url", method="POST", body={"url": args.url})
        if "error" in r:
            raise RuntimeError(f"navigation failed: {r['error']}")

        if not args.no_picture:
            result["screenshot"] = _take_screenshot(session_id)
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

    result = {"success": True}
    if not args.no_picture:
        result["screenshot"] = _take_screenshot(session_id)
    result["page_info"] = _get_page_info(session_id)
    return result


def _get_window_handles(session_id):
    """Get all window handles for the session."""
    r = _wd(f"/session/{session_id}/window/handles")
    return r.get("value", [])


def _switch_to_window(session_id, handle):
    """Switch to a specific window/tab."""
    _wd(f"/session/{session_id}/window", method="POST", body={"handle": handle})


def _handle_new_tab(session_id, handles_before):
    """If a new tab opened after an action, switch to it.
    Returns True if switched to a new tab, False otherwise."""
    handles_after = _get_window_handles(session_id)
    new_handles = [h for h in handles_after if h not in handles_before]
    if new_handles:
        _switch_to_window(session_id, new_handles[-1])
        return True
    return False


def action_click(args):
    """Click an element using JavaScript for reliability.
    Automatically detects and switches to new tabs opened by the click."""
    session_id = _load_session()
    if not session_id:
        return {"success": False, "error": "No active browser session. Use --action start first."}

    # Record window handles before click to detect new tabs
    handles_before = _get_window_handles(session_id)

    selector = args.selector
    js = """
    var el = document.querySelector(arguments[0]);
    if (!el) return {found: false};
    // Scroll into view
    el.scrollIntoView({behavior: 'smooth', block: 'center'});
    // Small delay for smooth scroll
    return new Promise(function(resolve) {
        setTimeout(function() {
            el.click();
            resolve({found: true, tag: el.tagName, text: (el.innerText || '').substring(0, 50)});
        }, 300);
    });
    """
    r = _execute_js(session_id, js, [selector])

    if "error" in r:
        return {"success": False, "error": f"Click failed: {r['error']}"}

    result = r.get("value", {})
    if not result or not result.get("found"):
        return {"success": False, "error": f"Element not found: {selector}"}

    time.sleep(1)

    # Detect and switch to new tab if one was opened (e.g., target="_blank" links)
    switched = _handle_new_tab(session_id, handles_before)

    if switched:
        # Extra wait for the new tab to finish loading
        time.sleep(1)

    screenshot = _take_screenshot(session_id)
    page_info = _get_page_info(session_id)

    response = {
        "success": True,
        "clicked": result,
        "screenshot": screenshot,
        "page_info": page_info
    }

    if switched:
        response["tab_switched"] = True
        response["message"] = "Clicked element opened a new tab; automatically switched to it."

    return response


def action_type(args):
    """Type text into an input element."""
    session_id = _load_session()
    if not session_id:
        return {"success": False, "error": "No active browser session. Use --action start first."}

    selector = args.selector
    text = args.text

    js = """
    var el = document.querySelector(arguments[0]);
    if (!el) return {found: false};
    el.scrollIntoView({behavior: 'smooth', block: 'center'});
    el.focus();
    el.value = '';
    el.value = arguments[1];
    // Dispatch events to trigger frameworks
    el.dispatchEvent(new Event('input', {bubbles: true}));
    el.dispatchEvent(new Event('change', {bubbles: true}));
    // A password field's value is not given back.
    return {found: true, tag: el.tagName, value: el.type === 'password' ? '' : el.value.substring(0, 50)};
    """
    r = _execute_js(session_id, js, [selector, text])

    if "error" in r:
        return {"success": False, "error": f"Type failed: {r['error']}"}

    result = r.get("value", {})
    if not result or not result.get("found"):
        return {"success": False, "error": f"Element not found: {selector}"}

    time.sleep(0.5)
    screenshot = _take_screenshot(session_id)
    page_info = _get_page_info(session_id)

    return {
        "success": True,
        "typed": result,
        "screenshot": screenshot,
        "page_info": page_info
    }


def action_screenshot(args):
    """Take a screenshot of the current page."""
    session_id = _load_session()
    if not session_id:
        return {"success": False, "error": "No active browser session. Use --action start first."}

    screenshot = _take_screenshot(session_id)
    if not screenshot:
        return {"success": False, "error": "Failed to take screenshot."}

    return {
        "success": True,
        "screenshot": screenshot
    }


def action_get_page_info(args):
    """Get page title, URL, and interactive elements."""
    session_id = _load_session()
    if not session_id:
        return {"success": False, "error": "No active browser session. Use --action start first."}

    page_info = _get_page_info(session_id)

    return {
        "success": True,
        "page_info": page_info
    }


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


def action_extract_svg(args):
    """Extract SVG element from the current page and save to a file."""
    session_id = _load_session()
    if not session_id:
        return {"success": False, "error": "No active browser session. Use --action start first."}

    # Extract SVG outerHTML from DOM
    svg_js = """
    var svg = document.querySelector('svg');
    if (!svg) return null;
    // Ensure standalone SVG with xmlns
    if (!svg.getAttribute('xmlns')) {
        svg.setAttribute('xmlns', 'http://www.w3.org/2000/svg');
    }
    return svg.outerHTML;
    """
    result = _execute_js(session_id, svg_js)
    svg_content = result.get("value")

    if not svg_content:
        return {"success": False, "error": "No SVG element found on the page."}

    # Save SVG to file
    timestamp = int(time.time() * 1000)
    filename = f"diagram_{timestamp}.svg"
    os.makedirs(SCREENSHOT_DIR, exist_ok=True)
    filepath = os.path.join(SCREENSHOT_DIR, filename)

    with open(filepath, "w", encoding="utf-8") as f:
        # Add XML declaration for standalone SVG
        f.write('<?xml version="1.0" encoding="UTF-8"?>\n')
        f.write(svg_content)

    return {
        "success": True,
        "svg_file": filename,
        "size": len(svg_content)
    }


def action_diagram_screenshot(args):
    """Take a screenshot of a rendered diagram, waiting for SVG to fully render.

    Unlike full_screenshot which uses scrollHeight (unreliable for async-rendered
    diagrams like DrawIO), this action polls for an SVG element, reads its exact
    bounding box, resizes the browser to fit, and takes a pixel-perfect capture.
    """
    session_id = _load_session()
    if not session_id:
        return {"success": False, "error": "No active browser session. Use --action start first."}

    # Poll for SVG element to appear and stabilize (DrawIO viewer renders async)
    max_wait = 10  # seconds
    poll_interval = 0.5
    elapsed = 0
    svg_dims = None

    while elapsed < max_wait:
        dims_js = """
        var svg = document.querySelector('svg');
        if (!svg) return null;
        var rect = svg.getBoundingClientRect();
        if (rect.width < 10 || rect.height < 10) return null;
        return {w: Math.ceil(rect.width), h: Math.ceil(rect.height)};
        """
        result = _execute_js(session_id, dims_js)
        dims = result.get("value")
        if dims and dims.get("w") and dims.get("h"):
            svg_dims = dims
            break
        time.sleep(poll_interval)
        elapsed += poll_interval

    if not svg_dims:
        return {"success": False, "error": "SVG element did not appear within timeout."}

    # Wait a bit more for any final rendering (CSS transitions, font loading)
    time.sleep(1)

    # Re-measure after stabilization
    result = _execute_js(session_id, """
    var svg = document.querySelector('svg');
    if (!svg) return null;
    var rect = svg.getBoundingClientRect();
    return {w: Math.ceil(rect.width), h: Math.ceil(rect.height)};
    """)
    final_dims = result.get("value")
    if final_dims and final_dims.get("w") and final_dims.get("h"):
        svg_dims = final_dims

    # Add padding around the diagram
    padding = 40
    target_w = min(svg_dims["w"] + padding * 2, 4000)
    target_h = min(svg_dims["h"] + padding * 2, 4000)

    # Resize browser window to fit the diagram exactly
    _wd(f"/session/{session_id}/window/rect", method="POST",
        body={"width": target_w, "height": target_h})
    time.sleep(1)

    # Scroll to top-left corner
    _execute_js(session_id, "window.scrollTo(0, 0)")
    time.sleep(0.5)

    # Take the screenshot
    screenshot = _take_screenshot(session_id)

    # Restore original viewport size
    _wd(f"/session/{session_id}/window/rect", method="POST",
        body={"width": VIEWPORT_WIDTH, "height": VIEWPORT_HEIGHT})

    if not screenshot:
        return {"success": False, "error": "Failed to take diagram screenshot."}

    return {
        "success": True,
        "screenshot": screenshot,
        "dimensions": {"width": svg_dims["w"], "height": svg_dims["h"]}
    }


def action_annotate_elements(args):
    """Annotate candidate elements with numbered labels and highlight boxes.
    Takes a JSON array of CSS selectors, injects visual labels, captures a screenshot,
    then removes the labels. Returns the annotated screenshot and element metadata."""
    session_id = _load_session()
    if not session_id:
        return {"success": False, "error": "No active browser session. Use --action start first."}

    try:
        selectors = json.loads(args.selectors)
    except (json.JSONDecodeError, TypeError):
        return {"success": False, "error": "Invalid selectors: must be a JSON array of CSS selector strings."}

    if not isinstance(selectors, list) or len(selectors) == 0:
        return {"success": False, "error": "selectors must be a non-empty array of CSS selector strings."}

    # Cap at 9 elements for readability
    selectors = selectors[:9]

    # Step 1: Inject numbered labels and highlight boxes for each selector
    inject_js = """
    var selectors = arguments[0];
    var results = [];
    for (var i = 0; i < selectors.length; i++) {
      var el = document.querySelector(selectors[i]);
      if (!el) { results.push({index: i+1, found: false, selector: selectors[i]}); continue; }
      var rect = el.getBoundingClientRect();
      if (rect.width === 0 && rect.height === 0) { results.push({index: i+1, found: false, selector: selectors[i]}); continue; }

      // Highlight box
      var hl = document.createElement('div');
      hl.className = 'monadic-annotation-hl';
      hl.style.cssText = 'position:fixed;top:'+rect.top+'px;left:'+rect.left+'px;' +
        'width:'+rect.width+'px;height:'+rect.height+'px;' +
        'border:3px solid #ff0000;background:rgba(255,0,0,0.08);' +
        'z-index:2147483646;pointer-events:none;border-radius:3px;';
      document.body.appendChild(hl);

      // Number label (positioned at top-left of element, adjusted for viewport edges)
      var labelTop = Math.max(2, rect.top - 28);
      var labelLeft = Math.max(2, rect.left);
      var label = document.createElement('div');
      label.className = 'monadic-annotation-label';
      label.textContent = (i + 1).toString();
      label.style.cssText = 'position:fixed;top:'+labelTop+'px;left:'+labelLeft+'px;' +
        'min-width:24px;height:24px;padding:0 6px;' +
        'background:#ff0000;color:white;' +
        'border-radius:12px;font:bold 14px/24px sans-serif;text-align:center;' +
        'z-index:2147483647;pointer-events:none;' +
        'border:2px solid white;box-shadow:0 2px 8px rgba(0,0,0,0.5);';
      document.body.appendChild(label);

      results.push({
        index: i+1, found: true, selector: selectors[i],
        tag: el.tagName.toLowerCase(),
        text: (el.textContent || '').trim().substring(0, 80),
        rect: {top: Math.round(rect.top), left: Math.round(rect.left),
               width: Math.round(rect.width), height: Math.round(rect.height)}
      });
    }
    return results;
    """
    inject_result = _execute_js(session_id, inject_js, [selectors])

    if "error" in inject_result:
        return {"success": False, "error": f"Failed to annotate elements: {inject_result['error']}"}

    # Step 2: Capture screenshot with annotations visible
    screenshot = _take_screenshot(session_id)

    # Step 3: Remove injected annotations
    cleanup_js = """
    var els = document.querySelectorAll('.monadic-annotation-label, .monadic-annotation-hl');
    var count = els.length;
    for (var i = 0; i < els.length; i++) { els[i].remove(); }
    return {removed: count};
    """
    _execute_js(session_id, cleanup_js)

    elements = inject_result.get("value", [])
    found_count = len([e for e in elements if e.get("found")])

    return {
        "success": True,
        "screenshot": screenshot,
        "elements": elements,
        "element_count": found_count
    }


def action_scroll(args):
    """Scroll the page in a direction. Supports up/down (relative) and top/bottom (absolute)."""
    session_id = _load_session()
    if not session_id:
        return {"success": False, "error": "No active browser session. Use --action start first."}

    direction = args.direction or "down"
    amount = args.amount or 500

    if direction == "bottom":
        js = "window.scrollTo(0, document.body.scrollHeight); return {scrollY: window.scrollY, scrollHeight: document.body.scrollHeight};"
    elif direction == "top":
        js = "window.scrollTo(0, 0); return {scrollY: window.scrollY, scrollHeight: document.body.scrollHeight};"
    else:
        if direction == "up":
            amount = -abs(amount)
        else:
            amount = abs(amount)
        js = f"window.scrollBy(0, {amount}); return {{scrollY: window.scrollY, scrollHeight: document.body.scrollHeight}};"

    r = _execute_js(session_id, js)

    time.sleep(0.5)
    screenshot = _take_screenshot(session_id)
    page_info = _get_page_info(session_id)

    scroll_info = r.get("value", {})

    return {
        "success": True,
        "scroll": scroll_info,
        "screenshot": screenshot,
        "page_info": page_info
    }


def action_press_key(args):
    """Send a key press using WebDriver Actions API.
    Automatically detects and switches to new tabs opened by the key press."""
    session_id = _load_session()
    if not session_id:
        return {"success": False, "error": "No active browser session. Use --action start first."}

    # Map key names to WebDriver key codes (Unicode PUA)
    key_map = {
        "Enter": "\uE007",
        "Escape": "\uE00C",
        "Tab": "\uE004",
        "ArrowUp": "\uE013",
        "ArrowDown": "\uE015",
        "ArrowLeft": "\uE012",
        "ArrowRight": "\uE014",
        "Backspace": "\uE003",
        "Space": "\uE00D",
    }

    key_name = args.key
    key_code = key_map.get(key_name)
    if not key_code:
        return {
            "success": False,
            "error": f"Unsupported key: {key_name}. Supported keys: {', '.join(key_map.keys())}"
        }

    # If a selector is provided, focus the element first
    if args.selector:
        js = """
        var el = document.querySelector(arguments[0]);
        if (!el) return {found: false};
        el.scrollIntoView({behavior: 'smooth', block: 'center'});
        el.focus();
        return {found: true, tag: el.tagName};
        """
        r = _execute_js(session_id, js, [args.selector])
        result = r.get("value", {})
        if not result or not result.get("found"):
            return {"success": False, "error": f"Element not found: {args.selector}"}
        time.sleep(0.3)

    # Record window handles before key press (Enter can open new tabs)
    handles_before = _get_window_handles(session_id)

    # Send key via WebDriver Actions API
    actions = {
        "actions": [
            {
                "type": "key",
                "id": "keyboard",
                "actions": [
                    {"type": "keyDown", "value": key_code},
                    {"type": "keyUp", "value": key_code}
                ]
            }
        ]
    }
    r = _wd(f"/session/{session_id}/actions", method="POST", body=actions)

    if "error" in r:
        return {"success": False, "error": f"Key press failed: {r['error']}"}

    # Release all actions
    _wd(f"/session/{session_id}/actions", method="DELETE")

    time.sleep(0.5)

    # Detect and switch to new tab if one was opened
    switched = _handle_new_tab(session_id, handles_before)
    if switched:
        time.sleep(1)

    screenshot = _take_screenshot(session_id)
    page_info = _get_page_info(session_id)

    response = {
        "success": True,
        "key": key_name,
        "screenshot": screenshot,
        "page_info": page_info
    }

    if switched:
        response["tab_switched"] = True
        response["message"] = "Key press opened a new tab; automatically switched to it."

    return response


def action_select(args):
    """Select an option from a <select> dropdown."""
    session_id = _load_session()
    if not session_id:
        return {"success": False, "error": "No active browser session. Use --action start first."}

    selector = args.selector
    value = args.value
    text = args.text

    if not value and not text:
        return {"success": False, "error": "Either --value or --text must be provided for select action."}

    # JavaScript to select an option by value or text
    js = """
    var el = document.querySelector(arguments[0]);
    if (!el) return {found: false};
    if (el.tagName.toLowerCase() !== 'select') return {found: true, error: 'Element is not a <select>'};

    var matchValue = arguments[1];
    var matchText = arguments[2];
    var options = Array.from(el.options);
    var matched = false;
    var available = [];

    for (var i = 0; i < options.length; i++) {
        available.push({value: options[i].value, text: options[i].text.trim()});
        if (matchValue && options[i].value === matchValue) {
            el.selectedIndex = i;
            matched = true;
            break;
        }
        if (matchText && options[i].text.trim().toLowerCase().includes(matchText.toLowerCase())) {
            el.selectedIndex = i;
            matched = true;
            break;
        }
    }

    if (!matched) {
        return {found: true, matched: false, available_options: available};
    }

    // Dispatch change and input events
    el.dispatchEvent(new Event('change', {bubbles: true}));
    el.dispatchEvent(new Event('input', {bubbles: true}));

    var selected = el.options[el.selectedIndex];
    return {found: true, matched: true, selected_value: selected.value, selected_text: selected.text.trim()};
    """
    r = _execute_js(session_id, js, [selector, value or "", text or ""])

    if "error" in r:
        return {"success": False, "error": f"Select failed: {r['error']}"}

    result = r.get("value", {})
    if not result or not result.get("found"):
        return {"success": False, "error": f"Element not found: {selector}"}

    if result.get("error"):
        return {"success": False, "error": result["error"]}

    if not result.get("matched"):
        return {
            "success": False,
            "error": "No matching option found.",
            "available_options": result.get("available_options", [])
        }

    time.sleep(0.5)
    screenshot = _take_screenshot(session_id)
    page_info = _get_page_info(session_id)

    return {
        "success": True,
        "selected": {
            "value": result.get("selected_value"),
            "text": result.get("selected_text")
        },
        "screenshot": screenshot,
        "page_info": page_info
    }


def action_back(args):
    """Navigate back in browser history."""
    session_id = _load_session()
    if not session_id:
        return {"success": False, "error": "No active browser session. Use --action start first."}

    r = _wd(f"/session/{session_id}/back", method="POST", body={})
    if "error" in r:
        return {"success": False, "error": f"Back navigation failed: {r['error']}"}

    time.sleep(1)
    screenshot = _take_screenshot(session_id)
    page_info = _get_page_info(session_id)

    return {
        "success": True,
        "screenshot": screenshot,
        "page_info": page_info
    }


def action_forward(args):
    """Navigate forward in browser history."""
    session_id = _load_session()
    if not session_id:
        return {"success": False, "error": "No active browser session. Use --action start first."}

    r = _wd(f"/session/{session_id}/forward", method="POST", body={})
    if "error" in r:
        return {"success": False, "error": f"Forward navigation failed: {r['error']}"}

    time.sleep(1)
    screenshot = _take_screenshot(session_id)
    page_info = _get_page_info(session_id)

    return {
        "success": True,
        "screenshot": screenshot,
        "page_info": page_info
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


def main():
    parser = argparse.ArgumentParser(description="Interactive Web Navigator")
    parser.add_argument("--action", required=True,
                        choices=["start", "navigate", "click", "type",
                                 "screenshot", "full_screenshot",
                                 "diagram_screenshot", "extract_svg",
                                 "check_render_error",
                                 "get_page_info", "annotate_elements",
                                 "scroll", "press_key", "select",
                                 "back", "forward", "stop", "status", "page_text"],
                        help="Action to perform")
    parser.add_argument("--url", help="URL for start/navigate actions")
    parser.add_argument("--selector", help="CSS selector for click/type/press_key/select actions")
    parser.add_argument("--text", help="Text for type/select actions")
    parser.add_argument("--direction", choices=["up", "down", "top", "bottom"], default="down",
                        help="Scroll direction")
    parser.add_argument("--amount", type=int, default=500,
                        help="Scroll amount in pixels")
    parser.add_argument("--key", help="Key name for press_key action (e.g., Enter, Escape, Tab)")
    parser.add_argument("--value", help="Value for select action")
    parser.add_argument("--selectors", type=str,
                        help="JSON array of CSS selectors for annotate_elements action")
    parser.add_argument("--headless", choices=["true", "false"], default="true",
                        help="Run browser in headless mode (default: true)")
    parser.add_argument("--session-id",
                        help="WebDriver session to use (unmanaged start: the one to close first)")
    parser.add_argument("--limit", type=int,
                        help="Characters of text at most (page_text)")
    parser.add_argument("--no-picture", action="store_true",
                        help="start/navigate: no screenshot (the caller does not use one)")
    parser.add_argument("--managed", action="store_true",
                        help="Sessions are named by the caller; the session file is not used")

    args = parser.parse_args()
    global REQUESTED_SESSION, MANAGED
    REQUESTED_SESSION = args.session_id
    MANAGED = args.managed

    actions = {
        "start": action_start,
        "navigate": action_navigate,
        "click": action_click,
        "type": action_type,
        "screenshot": action_screenshot,
        "full_screenshot": action_full_screenshot,
        "diagram_screenshot": action_diagram_screenshot,
        "extract_svg": action_extract_svg,
        "check_render_error": action_check_render_error,
        "get_page_info": action_get_page_info,
        "annotate_elements": action_annotate_elements,
        "scroll": action_scroll,
        "press_key": action_press_key,
        "select": action_select,
        "back": action_back,
        "forward": action_forward,
        "stop": action_stop,
        "status": action_status,
        "page_text": action_page_text,
    }

    result = actions[args.action](args)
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
