#!/usr/bin/env python3
"""Upload a release to the Factorio Mod Portal using Python 3 and curl."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import time
import zipfile


ROOT = Path(__file__).resolve().parents[1]
PORTAL = "https://mods.factorio.com"


def read_api_key(env_file):
    key = os.environ.get("FACTORIO_API_KEY", "").strip()
    if not key and env_file.exists():
        for line in env_file.read_text().splitlines():
            name, separator, value = line.removeprefix("export ").partition("=")
            if separator and name.strip() == "FACTORIO_API_KEY":
                # Parse literal values and optional quotes/comments, never shell code.
                parts = shlex.split(value, comments=True)
                if len(parts) > 1:
                    raise ValueError("FACTORIO_API_KEY must be a single value.")
                key = parts[0] if parts else ""
    if not key or any(c.isspace() for c in key):
        raise ValueError("Set FACTORIO_API_KEY in the environment or the local .env file.")
    return key


def curl_json(url, fields=(), api_key=None):
    # curl reads the URL and authorization from stdin, keeping both out of ps.
    config = ["url = " + json.dumps(url)]
    if api_key:
        config.append("header = " + json.dumps("Authorization: Bearer " + api_key))
    command = [
        "curl", "--disable", "--silent", "--show-error", "--fail-with-body",
        "--proto", "=https", "--connect-timeout", "15", "--max-time", "180",
        "--user-agent", "auto-train-manager-publisher",
        "--config", "-",
    ]
    for option, value in fields:
        command.extend([option, value])
    child_env = dict(os.environ)
    child_env.pop("FACTORIO_API_KEY", None)
    result = subprocess.run(command, input="\n".join(config) + "\n", text=True,
                            capture_output=True, env=child_env)
    try:
        data = json.loads(result.stdout)
    except json.JSONDecodeError:
        data = {}
    if not isinstance(data, dict):
        raise ValueError("The Mod Portal returned an unexpected response.")
    if result.returncode or data.get("error"):
        # Do not echo response bodies or curl diagnostics, which may contain tokens.
        code = data.get("error", "")
        detail = f", {code}" if isinstance(code, str) and re.fullmatch(r"[A-Za-z_]+", code) else ""
        raise ValueError(f"Mod Portal request failed (curl exit {result.returncode}{detail}).")
    if not data:
        raise ValueError("The Mod Portal did not return a JSON response.")
    return data


def build_release():
    info = json.loads((ROOT / "info.json").read_text())
    name, version = info["name"], info["version"]
    changelog = (ROOT / "changelog.txt").read_text().splitlines()
    if next(line for line in changelog if line.startswith("Version:")) != f"Version: {version}":
        raise ValueError("The newest changelog entry must match info.json's version.")
    subprocess.run(["bash", str(ROOT / "tools/package.sh")], check=True)
    archive = ROOT / "dist" / f"{name}_{version}.zip"
    with zipfile.ZipFile(archive) as package:
        if package.testzip():
            raise ValueError("The release ZIP is corrupt.")
        if any(Path(path).name.startswith(".env") for path in package.namelist()):
            raise ValueError("The release ZIP contains an env file.")
        if json.loads(package.read(f"{name}/info.json")) != info:
            raise ValueError("The release ZIP metadata does not match info.json.")
    return info, archive


def publish(info, archive, api_key):
    name, version = info["name"], info["version"]
    details_url = f"{PORTAL}/api/mods/{name}"
    # Fresh URLs avoid cached release lists before and immediately after upload.
    details = curl_json(f"{details_url}?t={time.time_ns()}")
    if any(release["version"] == version for release in details["releases"]):
        raise ValueError(f"Version {version} is already published. Bump info.json and changelog.txt first.")
    response = curl_json(f"{PORTAL}/api/v2/mods/releases/init_upload",
                         [("--form-string", f"mod={name}")], api_key=api_key)
    upload_url = response.get("upload_url", "")
    if not upload_url.startswith("https://"):
        raise ValueError("The Mod Portal did not return an HTTPS upload URL.")
    print(f"Uploading {name} {version}...", flush=True)
    # Quote the form filename for curl, including paths containing spaces.
    quoted_path = str(archive).replace("\\", "\\\\").replace('"', '\\"')
    response = curl_json(upload_url, [("--form", f'file=@"{quoted_path}";type=application/zip')])
    if response.get("success") is not True:
        raise ValueError("The Mod Portal did not confirm a successful upload.")
    details = curl_json(f"{details_url}?t={time.time_ns()}")
    release = next((r for r in details["releases"] if r["version"] == version), None)
    if not release or release.get("sha1") != hashlib.sha1(archive.read_bytes()).hexdigest():
        raise ValueError("Upload succeeded, but the public release checksum is not verified. Check the portal before retrying.")
    print(f"Published and verified {name} {version}: {PORTAL}/mod/{name}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--env-file", type=Path, default=ROOT / ".env",
                        help="Local env file, default: the project's .env")
    parser.add_argument("--dry-run", action="store_true",
                        help="Build and validate the ZIP without credentials or network requests")
    args = parser.parse_args()
    try:
        key = None if args.dry_run else read_api_key(args.env_file)
        info, archive = build_release()
        if args.dry_run:
            print(f"Dry run passed for {info['name']} {info['version']}; nothing uploaded.")
        else:
            publish(info, archive, key)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        print(f"Publish failed: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
