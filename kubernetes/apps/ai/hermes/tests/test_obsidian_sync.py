"""Offline startup-contract tests; these do not authenticate or sync a vault.

Run: python3 -m unittest discover -s kubernetes/apps/ai/hermes/tests -v
"""

import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "app" / "obsidian-sync.sh"
CONFIG_ARGS = [
    "sync-config", "--path", "/vault", "--mode", "bidirectional",
    "--conflict-strategy", "conflict", "--configs", "",
    "--file-types", "image,pdf", "--device-name", "hermes",
]
SYNC_ARGS = ["sync", "--path", "/vault", "--continuous"]


class ObsidianStartupTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(
            prefix="obsidian-startup-test-", dir=os.environ.get("TMPDIR")
        )
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.home = self.root / "home"
        self.home.mkdir()
        self.calls = self.root / "calls.jsonl"
        self.env = dict(os.environ, HOME=str(self.home), CALL_LOG=str(self.calls))
        self.env["PATH"] = str(self.root) + os.pathsep + os.environ["PATH"]
        # Test double records argument boundaries and simulates exit statuses.
        ob = self.root / "ob"
        ob.write_text(
            "#!/usr/bin/env python3\n"
            "import json, os, sys\n"
            "with open(os.environ['CALL_LOG'], 'a') as f:\n"
            "    f.write(json.dumps(sys.argv[1:]) + '\\n')\n"
            "key = 'CONFIG_EXIT' if sys.argv[1] == 'sync-config' else 'SYNC_EXIT'\n"
            "sys.exit(int(os.environ.get(key, '0')))\n"
        )
        ob.chmod(0o755)

    def recorded_calls(self):
        if not self.calls.exists():
            return []
        return [json.loads(line) for line in self.calls.read_text().splitlines()]

    def enable(self):
        (self.home / ".sync-enabled").touch()

    def run_script(self):
        return subprocess.run(
            ["sh", str(SCRIPT)], env=self.env, capture_output=True, text=True,
            timeout=10, check=False,
        )

    def test_unconfigured_waits_without_invoking_ob_and_accepts_sigterm(self):
        proc = subprocess.Popen(
            ["sh", str(SCRIPT)], env=self.env, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True, start_new_session=True,
        )
        try:
            # Only the first startup message is expected before the wait loop.
            assert proc.stdout is not None
            self.assertIn("awaiting bootstrap", proc.stdout.readline())
            self.assertIsNone(proc.poll())
            self.assertEqual(self.recorded_calls(), [])
            proc.send_signal(signal.SIGTERM)
            self.assertEqual(proc.wait(timeout=3), 0)
            self.assertEqual(self.recorded_calls(), [])
        finally:
            # Also clean up a background sleep child if the shell exited first.
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            proc.communicate(timeout=3)

    def test_enabled_configures_bidirectional_before_continuous_sync(self):
        self.enable()
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.recorded_calls(), [CONFIG_ARGS, SYNC_ARGS])

    def test_configuration_failure_never_starts_sync(self):
        self.enable()
        self.env["CONFIG_EXIT"] = "23"
        result = self.run_script()
        self.assertEqual(result.returncode, 23)
        self.assertEqual(self.recorded_calls(), [CONFIG_ARGS])

    def test_sync_failure_propagates_for_kubernetes_restart(self):
        self.enable()
        self.env["SYNC_EXIT"] = "24"
        result = self.run_script()
        self.assertEqual(result.returncode, 24)
        self.assertEqual(self.recorded_calls(), [CONFIG_ARGS, SYNC_ARGS])

    def test_marker_enables_already_waiting_process(self):
        proc = subprocess.Popen(
            ["sh", str(SCRIPT)], env=self.env, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True, start_new_session=True,
        )
        try:
            assert proc.stdout is not None
            self.assertIn("awaiting bootstrap", proc.stdout.readline())
            self.enable()
            _, stderr = proc.communicate(timeout=8)
            self.assertEqual(proc.returncode, 0, stderr)
            self.assertEqual(self.recorded_calls(), [CONFIG_ARGS, SYNC_ARGS])
        finally:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            proc.communicate(timeout=3)


if __name__ == "__main__":
    unittest.main()
