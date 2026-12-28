#!/usr/bin/env python3
"""
HTML Debug Tool for AutoForge
Opens an HTML file in a browser that reaches no network and no other file,
and gives the page's errors, what is on it, and a screenshot
"""

import argparse
import base64
import os
import json
import sys
import time
from selenium import webdriver
from selenium.webdriver.chrome.options import Options
from selenium.webdriver.common.by import By
from selenium.common.exceptions import WebDriverException, TimeoutException
from pathlib import Path

# The page is code a model wrote: its requests, by name or by address, go to
# a proxy that is not there, those to this machine too.
NO_NETWORK = [
    "--proxy-server=http://127.0.0.1:9",
    "--proxy-bypass-list=<-loopback>",
    "--host-resolver-rules=MAP * ~NOTFOUND",
    "--force-webrtc-ip-handling-policy=disable_non_proxied_udp",
]

# Seconds a page may take to load: one whose script never ends is given up
LOAD_LIMIT = 20

# An address without an origin has no storage: the page gets one that lasts
# as long as the check, so that using it is not taken for an error of the page
STORAGE = """
for (const name of ['localStorage', 'sessionStorage']) {
  try { window[name]; } catch (_) {
    const kept = new Map();
    Object.defineProperty(window, name, { value: {
      getItem: key => kept.has(String(key)) ? kept.get(String(key)) : null,
      setItem: (key, value) => { kept.set(String(key), String(value)); },
      removeItem: key => { kept.delete(String(key)); },
      clear: () => kept.clear(),
      key: index => [...kept.keys()][index] ?? null,
      get length() { return kept.size; }
    } });
  }
}
"""

def page_address(html_path):
    """The page as an address that holds it: a page opened from file:// can
    show other files, in a frame or by going to them"""
    page = base64.b64encode(Path(html_path).read_bytes()).decode("ascii")
    return f"data:text/html;charset=utf-8;base64,{page}"

def create_driver():
    """Create and configure Chrome WebDriver using remote Selenium service"""
    chrome_options = Options()
    chrome_options.add_argument("--headless")
    chrome_options.add_argument("--no-sandbox")
    chrome_options.add_argument("--disable-dev-shm-usage")
    chrome_options.add_argument("--disable-gpu")
    for argument in NO_NETWORK:
        chrome_options.add_argument(argument)
    chrome_options.set_capability("goog:loggingPrefs", {"browser": "ALL"})

    # Connect to Selenium service
    driver = webdriver.Remote(
        command_executor='http://selenium_service:4444/wd/hub',
        options=chrome_options
    )

    # Chrome's log, which the remote driver has no method for
    driver.command_executor._commands["getBrowserLog"] = ("POST", "/session/$sessionId/se/log")
    driver.command_executor._commands["cdp"] = ("POST", "/session/$sessionId/goog/cdp/execute")
    try:
        driver.set_page_load_timeout(LOAD_LIMIT)
        driver.execute("cdp", {"cmd": "Page.addScriptToEvaluateOnNewDocument", "params": {"source": STORAGE}})
    except Exception:
        driver.quit()
        raise
    return driver

def debug_html(html_path):
    """Debug an HTML file and return analysis results"""
    debug_start = time.time()
    results = {
        'success': True,
        'errors': [],
        'warnings': [],
        'console_logs': [],
        'javascript_errors': [],
        'requests_outside': [],
        'performance': {},
        'functionality_tests': [],
        'selenium_timing': {}
    }

    driver = None

    try:
        # Check if file exists
        if not Path(html_path).exists():
            results['success'] = False
            results['errors'].append(f"HTML file not found: {html_path}")
            return results

        # Create driver
        selenium_connect_start = time.time()
        driver = create_driver()
        selenium_connect_time = time.time() - selenium_connect_start
        results['selenium_timing']['connect_time'] = round(selenium_connect_time, 2)

        # Load the HTML file
        page_load_start = time.time()
        address = page_address(html_path)
        driver.get(address)

        # Wait for page to load
        time.sleep(2)
        page_load_time = time.time() - page_load_start
        results['selenium_timing']['page_load_time'] = round(page_load_time, 2)

        # The page's errors and messages. checked_errors says whether they
        # could be read: none found is not the same as not looked.
        try:
            for log in driver.execute("getBrowserLog", {"type": "browser"})["value"]:
                message = log['message'].replace(address, 'the page')
                entry = {'message': message[:500], 'timestamp': log['timestamp']}
                if log.get('source') == 'network':
                    if not message.startswith(('the page', 'data:')):
                        results['requests_outside'].append(entry)
                elif log['level'] == 'SEVERE':
                    results['javascript_errors'].append(entry)
                elif log['level'] == 'WARNING':
                    results['warnings'].append(entry)
                else:
                    results['console_logs'].append({'level': log['level'], **entry})
            results['checked_errors'] = True
        except Exception as e:
            results['checked_errors'] = False
            results['warnings'].append({
                'message': f'The page\'s errors could not be read: {str(e)}',
                'timestamp': time.time()
            })

        # Check page title
        if driver.title:
            results['page_title'] = driver.title

        # Check for forms
        forms = driver.find_elements(By.TAG_NAME, 'form')
        if forms:
            results['functionality_tests'].append({
                'test': f'Found {len(forms)} form(s)',
                'passed': True,
                'count': len(forms)
            })

        # Check for buttons
        buttons = driver.find_elements(By.TAG_NAME, 'button')
        inputs = driver.find_elements(By.CSS_SELECTOR, 'input[type="button"], input[type="submit"]')
        total_buttons = len(buttons) + len(inputs)
        if total_buttons > 0:
            results['functionality_tests'].append({
                'test': f'Found {total_buttons} button(s)',
                'passed': True,
                'count': total_buttons
            })

        # Check for interactive elements
        interactive = driver.find_elements(By.CSS_SELECTOR, 'input, textarea, select, button, a[href]')
        results['functionality_tests'].append({
            'test': f'Found {len(interactive)} interactive element(s)',
            'passed': len(interactive) > 0,
            'count': len(interactive)
        })

        # Execute simple JavaScript to test if JS is working
        try:
            js_test = driver.execute_script("return typeof document !== 'undefined' && document.body !== null;")
            results['functionality_tests'].append({
                'test': 'JavaScript execution',
                'passed': js_test == True
            })
        except Exception as e:
            results['functionality_tests'].append({
                'test': 'JavaScript execution',
                'passed': False,
                'error': str(e)
            })

        # Get performance metrics
        try:
            performance = driver.execute_script("""
                var performance = window.performance || {};
                var timing = performance.timing || {};
                return {
                    'loadTime': timing.loadEventEnd - timing.navigationStart,
                    'domReadyTime': timing.domContentLoadedEventEnd - timing.navigationStart,
                    'renderTime': timing.domComplete - timing.domLoading
                };
            """)
            results['performance'] = performance
        except Exception:
            pass

        # Capture viewport screenshot for visual verification
        try:
            # Set a reasonable viewport size
            driver.set_window_size(1280, 900)
            time.sleep(0.5)
            # Beside the page it checks (the project's folder in the chat's
            # folder), never at the top of the shared folder; the path given
            # back is the one in the shared folder.
            page_dir = os.path.dirname(os.path.realpath(html_path))
            shared = "/monadic/data"
            if not page_dir.startswith(shared + "/"):
                raise RuntimeError("The page is not in the shared folder")
            screenshot_filename = f"autoforge_debug_{int(time.time())}.png"
            screenshot_path = os.path.join(page_dir, screenshot_filename)
            driver.save_screenshot(screenshot_path)
            if Path(screenshot_path).exists():
                results['screenshot'] = os.path.relpath(screenshot_path, shared)
                results['viewport'] = {'width': 1280, 'height': 900}
        except Exception as e:
            results['warnings'].append({
                'message': f'Screenshot capture failed: {str(e)}',
                'timestamp': time.time()
            })

    except TimeoutException:
        results['success'] = False
        results['errors'].append(f"The page did not finish loading in {LOAD_LIMIT} seconds: a script may never end.")
    except WebDriverException as e:
        results['success'] = False
        results['errors'].append(f"WebDriver error: {str(e)}")
    except Exception as e:
        results['success'] = False
        results['errors'].append(f"Unexpected error: {str(e)}")
    finally:
        if driver:
            driver.quit()

    # Add timing information
    debug_end = time.time()
    results['selenium_timing']['total_duration'] = round(debug_end - debug_start, 2)

    return results

def main():
    parser = argparse.ArgumentParser(description='Debug HTML file using Selenium')
    parser.add_argument('html_path', help='Path to the HTML file to debug')
    parser.add_argument('--json', action='store_true', help='Output results as JSON')

    args = parser.parse_args()

    # Run debug
    results = debug_html(args.html_path)

    # Output results
    if args.json:
        print(json.dumps(results, indent=2))
    else:
        # Human-readable output
        if results['success']:
            print("SUCCESS: HTML debug completed")
        else:
            print("ERROR: Debug failed")

        if results['javascript_errors']:
            print("\nJavaScript Errors:")
            for error in results['javascript_errors']:
                print(f"  - {error['message']}")

        if results['requests_outside']:
            print("\nRequests outside the page:")
            for request in results['requests_outside']:
                print(f"  - {request['message']}")

        if results['warnings']:
            print("\nWarnings:")
            for warning in results['warnings']:
                print(f"  - {warning['message']}")

        if results['functionality_tests']:
            print("\nFunctionality Tests:")
            for test in results['functionality_tests']:
                status = "✓" if test['passed'] else "✗"
                print(f"  {status} {test['test']}")

        if results['selenium_timing']:
            print(f"\nTiming:")
            print(f"  Total: {results['selenium_timing'].get('total_duration', 'N/A')}s")
            print(f"  Connect: {results['selenium_timing'].get('connect_time', 'N/A')}s")
            print(f"  Load: {results['selenium_timing'].get('page_load_time', 'N/A')}s")

if __name__ == "__main__":
    main()
