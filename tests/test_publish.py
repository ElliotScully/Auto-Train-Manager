"""Offline publisher checks. Run: python3 -m unittest discover -s tests -p test_publish.py"""

import contextlib
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch


spec = importlib.util.spec_from_file_location("publish", Path(__file__).resolve().parents[1] / "tools/publish.py")
publish = importlib.util.module_from_spec(spec)
spec.loader.exec_module(publish)


class PublishTests(unittest.TestCase):
    def test_env_values_are_literal_and_exported_key_takes_precedence(self):
        with tempfile.TemporaryDirectory() as directory:
            env_file = Path(directory) / ".env"
            env_file.write_text("# local config\nexport FACTORIO_API_KEY='$(whoami)' # literal\n")
            with patch.dict(os.environ, {}, clear=True):
                self.assertEqual(publish.read_api_key(env_file), "$(whoami)")
            with patch.dict(os.environ, {"FACTORIO_API_KEY": "exported-test-key"}):
                self.assertEqual(publish.read_api_key(env_file), "exported-test-key")

    def test_curl_credentials_and_upload_url_stay_out_of_arguments(self):
        key = "private-test-key"
        url = "https://uploads.example.test/upload?token=private-upload-token"
        response = subprocess.CompletedProcess([], 0, '{"success":true}', "")
        with patch.dict(os.environ, {"FACTORIO_API_KEY": key}), \
                patch.object(publish.subprocess, "run", return_value=response) as run:
            self.assertEqual(publish.curl_json(url, api_key=key), {"success": True})
        args, kwargs = run.call_args
        self.assertNotIn(key, " ".join(args[0]))
        self.assertNotIn(url, " ".join(args[0]))
        self.assertNotIn("FACTORIO_API_KEY", kwargs["env"])
        self.assertIn("Authorization: Bearer " + key, kwargs["input"])
        self.assertIn(url, kwargs["input"])

    def test_api_failures_do_not_echo_response_bodies_or_diagnostics(self):
        response = subprocess.CompletedProcess([], 22, json.dumps({
            "error": "InvalidApiKey", "message": "private-test-key",
        }), "https://uploads.example.test/?token=private-token")
        with patch.object(publish.subprocess, "run", return_value=response):
            with self.assertRaises(ValueError) as caught:
                publish.curl_json("https://example.test", api_key="private-test-key")
        self.assertIn("InvalidApiKey", str(caught.exception))
        self.assertNotIn("private", str(caught.exception))

    def test_duplicate_release_stops_before_upload(self):
        info = {"name": "auto-train-manager", "version": "0.4.1"}
        with patch.object(publish, "curl_json", return_value={"releases": [{"version": "0.4.1"}]}) as api:
            with self.assertRaisesRegex(ValueError, "already published"):
                publish.publish(info, Path("unused.zip"), "test-key")
        self.assertEqual(api.call_count, 1)

    def test_upload_uses_two_steps_and_verifies_public_checksum(self):
        info = {"name": "auto-train-manager", "version": "0.4.1"}
        with tempfile.TemporaryDirectory(prefix="atm publish ") as directory:
            archive = Path(directory) / "auto-train-manager_0.4.1.zip"
            archive.write_bytes(b"test archive")
            release = {"version": "0.4.1", "sha1": hashlib.sha1(archive.read_bytes()).hexdigest()}
            replies = [
                {"releases": []},
                {"upload_url": "https://uploads.example.test/upload?token=test-token"},
                {"success": True},
                {"releases": [release]},
            ]
            with patch.object(publish, "curl_json", side_effect=replies) as api, \
                    patch.object(publish.time, "time_ns", side_effect=[1, 2]), \
                    contextlib.redirect_stdout(io.StringIO()):
                publish.publish(info, archive, "test-key")
            calls = api.call_args_list
            self.assertEqual(calls[1].args[0], publish.PORTAL + "/api/v2/mods/releases/init_upload")
            self.assertEqual(calls[1].kwargs["api_key"], "test-key")
            self.assertEqual(calls[2].args[0], replies[1]["upload_url"])
            self.assertEqual(calls[2].args[1], [("--form", f'file=@"{archive}";type=application/zip')])
            self.assertNotIn("api_key", calls[2].kwargs)
            self.assertEqual(calls[0].args[0], publish.PORTAL + "/api/mods/auto-train-manager?t=1")
            self.assertEqual(calls[3].args[0], publish.PORTAL + "/api/mods/auto-train-manager?t=2")


if __name__ == "__main__":
    unittest.main()
