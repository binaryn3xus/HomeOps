"""Offline contract tests for the read-only unifi-get helper.

Run: python3 -m unittest discover -s kubernetes/apps/ai/hermes/tests -v
"""

from http.server import BaseHTTPRequestHandler, HTTPServer
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import threading
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "app" / "unifi-get.py"


def load_module():
    spec = importlib.util.spec_from_file_location("unifi_get", SCRIPT)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class _MockUniFiHandler(BaseHTTPRequestHandler):
    seen_requests: list[tuple[str, str, str | None, str | None]] = []

    def log_message(self, format, *args):  # noqa: A002
        return

    def do_GET(self):  # noqa: N802
        self.__class__.seen_requests.append((
            self.command,
            self.path,
            self.headers.get("X-API-Key"),
            self.headers.get("Accept"),
        ))
        if self.path == "/proxy/network/integration/v1/sites":
            body = json.dumps({"data": [{"id": "site-1", "internalReference": "default"}]}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(body)
        elif self.path == "/proxy/network/v2/api/site/default/html-fallback":
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()
            self.wfile.write(b"<!doctype html><html><body>Login</body></html>")
        elif self.path == "/proxy/network/v2/api/site/default/unauthorized":
            self.send_response(401)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(b'{"error":"unauthorized"}')
        else:
            self.send_response(404)
            self.end_headers()


class UniFiGetTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = load_module()
        cls.server = HTTPServer(("127.0.0.1", 0), _MockUniFiHandler)
        cls.base_url = f"http://127.0.0.1:{cls.server.server_port}"
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()

    def setUp(self):
        _MockUniFiHandler.seen_requests.clear()

    def run_cli(self, *args: str, env_overrides: dict[str, str] | None = None):
        env = {k: v for k, v in os.environ.items() if k not in ("UNIFI_URL", "UP_UNIFI_DEFAULT_URL", "UNIFI_API_KEY")}
        if env_overrides:
            env.update(env_overrides)
        return subprocess.run(
            [sys.executable, str(SCRIPT), *args],
            env=env,
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )

    def test_alias_sends_x_api_key_and_returns_json(self):
        result = self.run_cli(
            "sites",
            env_overrides={"UNIFI_URL": self.base_url, "UNIFI_API_KEY": "super-secret-key"},
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        payload = json.loads(result.stdout)
        self.assertEqual(payload["data"][0]["id"], "site-1")
        self.assertEqual(
            _MockUniFiHandler.seen_requests,
            [("GET", "/proxy/network/integration/v1/sites", "super-secret-key", "application/json")],
        )

    def test_html_fallback_is_rejected(self):
        result = self.run_cli(
            "/proxy/network/v2/api/site/default/html-fallback",
            env_overrides={"UNIFI_URL": self.base_url, "UNIFI_API_KEY": "super-secret-key"},
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("HTML instead of JSON", result.stderr)
        self.assertNotIn("super-secret-key", result.stderr)

    def test_http_error_never_leaks_api_key(self):
        result = self.run_cli(
            "/proxy/network/v2/api/site/default/unauthorized",
            env_overrides={"UNIFI_URL": self.base_url, "UNIFI_API_KEY": "super-secret-key"},
        )
        self.assertEqual(result.returncode, 1)
        self.assertIn("HTTP 401", result.stderr)
        self.assertNotIn("super-secret-key", result.stderr)
        self.assertNotIn("super-secret-key", result.stdout)

    def test_rejects_full_urls_and_path_traversal(self):
        for bad in (
            "https://10.0.30.1/proxy/network/integration/v1/sites",
            "/proxy/network/../../etc/passwd",
            "/proxy/network/%2e%2e/other",
            "/api/other",
            "unknown-alias",
        ):
            with self.subTest(bad=bad):
                with self.assertRaises(ValueError):
                    self.mod.resolve_target(bad)

    def test_list_does_not_require_env_vars(self):
        result = self.run_cli("list")
        self.assertEqual(result.returncode, 0, result.stderr)
        aliases = json.loads(result.stdout)
        self.assertIn("firewall-policies", aliases)
        self.assertIn("port-forwards", aliases)

    def test_missing_unifi_url_reports_clear_error(self):
        result = self.run_cli("sites", env_overrides={"UNIFI_API_KEY": "super-secret-key"})
        self.assertEqual(result.returncode, 1)
        self.assertIn("UNIFI_URL", result.stderr)
        self.assertNotIn("super-secret-key", result.stderr)


if __name__ == "__main__":
    unittest.main()
