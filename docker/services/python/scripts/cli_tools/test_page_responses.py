import json
import os
import sys
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import page_responses  # noqa: E402


def entry(method, **params):
    return {"message": json.dumps({"message": {"method": method, "params": params}})}


def answer(status, value):
    response = mock.Mock(status_code=status)
    response.json.return_value = {"value": value}
    return response


class ResponsesTest(unittest.TestCase):
    def test_lists_every_answer_with_its_address(self):
        log = [
            entry("Network.requestWillBeSent", type="Document", request={"url": "https://a.example/"}),
            entry("Network.requestWillBeSent", type="Document", request={"url": "https://b.example/"},
                  redirectResponse={"url": "https://a.example/", "remoteIPAddress": "93.184.216.34"}),
            entry("Network.responseReceived", type="Document",
                  response={"url": "https://b.example/", "remoteIPAddress": "93.184.216.35"}),
            entry("Network.responseReceived", type="Fetch",
                  response={"url": "http://10.0.0.1/api", "remoteIPAddress": "10.0.0.1"}),
            entry("Network.responseReceived", type="Script",
                  response={"url": "https://cdn.example/x.js", "fromDiskCache": True}),
            entry("Network.webSocketCreated", requestId="w1", url="wss://ws.example/"),
            entry("Network.webSocketHandshakeResponseReceived", requestId="w1", response={"status": 101}),
        ]
        with mock.patch.object(page_responses.requests, "post", return_value=answer(200, log)):
            found = page_responses.responses("s")
        self.assertEqual(found, [
            {"url": "https://a.example/", "address": "93.184.216.34"},
            {"url": "https://b.example/", "address": "93.184.216.35"},
            {"url": "http://10.0.0.1/api", "address": "10.0.0.1"},
            {"url": "https://cdn.example/x.js", "address": ""},
            {"url": "wss://ws.example/", "address": ""},
        ])

    def test_a_log_that_cannot_be_read_is_none(self):
        with mock.patch.object(page_responses.requests, "post", return_value=answer(500, [])):
            self.assertIsNone(page_responses.responses("s"))
        with mock.patch.object(page_responses.requests, "post", side_effect=OSError("down")):
            self.assertIsNone(page_responses.responses("s"))
        with mock.patch.object(page_responses.requests, "post", return_value=answer(200, [{"message": "x"}])):
            self.assertIsNone(page_responses.responses("s"))


if __name__ == "__main__":
    unittest.main()
