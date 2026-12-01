import argparse
import io
import os
import sys
import unittest
from contextlib import redirect_stderr, redirect_stdout
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import web_navigator  # noqa: E402

MARKER = "mk-page-text-marker"


def args(limit=None):
    return argparse.Namespace(limit=limit)


class PageTextTest(unittest.TestCase):
    def setUp(self):
        web_navigator.REQUESTED_SESSION = "s-1"
        web_navigator.MANAGED = True
        self.calls = []

    def answer(self, script_value, url="https://example.com/a"):
        def wd(path, method="GET", body=None, timeout=30):
            self.calls.append((path, method, body))
            if path.endswith("/execute/sync"):
                return {"value": script_value}
            return {"value": url}
        return wd

    def test_runs_only_the_fixed_script_with_the_limit(self):
        with mock.patch.object(web_navigator, "_wd", self.answer({"title": "T", "text": "Body"})):
            result = web_navigator.action_page_text(args(1000))
        self.assertEqual(result, {"success": True, "title": "T", "url": "https://example.com/a", "text": "Body"})
        path, method, body = [c for c in self.calls if c[0].endswith("/execute/sync")][0]
        self.assertEqual(path, "/session/s-1/execute/sync")
        self.assertEqual(body, {"script": "return (" + web_navigator.PAGE_TEXT_SCRIPT + ")(arguments[0]);",
                                "args": [1000]})

    def test_keeps_to_the_limit_whatever_the_page_returns(self):
        with mock.patch.object(web_navigator, "_wd", self.answer({"title": "T", "text": "x" * 70000})):
            self.assertEqual(len(web_navigator.action_page_text(args(None))["text"]), web_navigator.PAGE_TEXT_MAX)
            self.assertEqual(len(web_navigator.action_page_text(args(10 ** 9))["text"]), web_navigator.PAGE_TEXT_MAX)
            self.assertEqual(len(web_navigator.action_page_text(args(10))["text"]), 10)
            self.assertEqual(self.calls[-2][2]["args"], [10])

    def test_fails_with_a_fixed_code_and_prints_nothing_of_the_page(self):
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            with mock.patch.object(web_navigator, "_wd", self.answer({"title": MARKER, "text": None})):
                self.assertEqual(web_navigator.action_page_text(args(100)), {"success": False, "error_code": "fetch_failed"})
            with mock.patch.object(web_navigator, "_wd", side_effect=RuntimeError(MARKER)):
                self.assertEqual(web_navigator.action_page_text(args(100)), {"success": False, "error_code": "fetch_failed"})
            with mock.patch.object(web_navigator, "_load_session", return_value=None):
                self.assertEqual(web_navigator.action_page_text(args(100)), {"success": False, "error_code": "no_browser"})
        self.assertNotIn(MARKER, out.getvalue() + err.getvalue())

    def test_reads_no_field_value(self):
        script = web_navigator.PAGE_TEXT_SCRIPT
        self.assertNotIn(".value", script)
        for skipped in ("input", "textarea", "select", "[contenteditable]"):
            self.assertIn(skipped, script)


if __name__ == "__main__":
    unittest.main()
