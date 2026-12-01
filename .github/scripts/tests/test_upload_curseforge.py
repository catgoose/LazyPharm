"""Exercise release uploads with fake gh/curl commands; never contact a service."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import zipfile


SCRIPT = Path(__file__).resolve().parents[1] / "upload-curseforge.sh"


class UploadTests(unittest.TestCase):
    def test_upload_and_failure_paths(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            binaries = root / "bin"
            binaries.mkdir()
            archive = root / "fixture.zip"
            with zipfile.ZipFile(archive, "w") as package:
                package.writestr("LazyPharm/LazyPharm.toc", "## Version: 0.1.3\n")
            digest = "sha256:" + hashlib.sha256(archive.read_bytes()).hexdigest()
            gh = binaries / "gh"
            gh.write_text('''#!/usr/bin/env python3
import json, os, pathlib, shutil, sys
args = sys.argv[1:]
if args[:2] == ["release", "view"]:
    print(json.dumps({"tagName": os.environ["RELEASE_TAG"],
        "isDraft": os.getenv("MOCK_DRAFT") == "true",
        "body": 'Notes with "quotes" and a newline\\nSecond line.',
        "assets": [{"name": "LazyPharm.zip", "digest": os.environ["MOCK_DIGEST"]}]}))
elif args[:2] == ["release", "download"]:
    shutil.copy2(os.environ["MOCK_ZIP"], pathlib.Path(args[args.index("--dir") + 1]) / "LazyPharm.zip")
elif args[0] == "api":
    print("abc123")
else:
    sys.exit(3)
''')
            curl = binaries / "curl"
            curl.write_text('''#!/usr/bin/env python3
import hashlib, json, os, pathlib, sys
args = sys.argv[1:]
assert "--retry" not in args
assert args[args.index("--header") + 1] == "X-Api-Token: " + os.environ["CURSEFORGE_API_TOKEN"]
assert args[-1] == "https://wow.curseforge.com/api/projects/12345/upload-file"
forms = [args[i + 1] for i, a in enumerate(args) if a == "--form"]
metadata = json.loads(pathlib.Path(next(f.split("<", 1)[1] for f in forms if f.startswith("metadata=<"))).read_text())
archive = pathlib.Path(next(f.split("@", 1)[1] for f in forms if f.startswith("file=@")))
pathlib.Path(os.environ["MOCK_REQUEST"]).write_text(json.dumps({"metadata": metadata,
    "digest": "sha256:" + hashlib.sha256(archive.read_bytes()).hexdigest()}))
pathlib.Path(args[args.index("--output") + 1]).write_text(os.getenv("MOCK_RESPONSE", '{"id":98765}'))
if os.getenv("MOCK_CURL_FAIL"):
    sys.exit(22)
''')
            gh.chmod(0o755)
            curl.chmod(0o755)
            request = root / "request.json"
            environment = {
                **os.environ,
                "PATH": str(binaries) + ":" + os.environ["PATH"],
                "GH_REPO": "catgoose/LazyPharm", "RELEASE_TAG": "v0.1.3",
                "BUILD_COMMIT": "abc123", "CURSEFORGE_API_TOKEN": "test-token-never-log",
                "CURSEFORGE_PROJECT_ID": "12345", "CURSEFORGE_GAME_VERSION_IDS": "456,789",
                "MOCK_ZIP": str(archive), "MOCK_DIGEST": digest,
                "MOCK_REQUEST": str(request), "GITHUB_STEP_SUMMARY": str(root / "summary"),
            }
            cases = [
                ({}, "release"),
                ({"RELEASE_TAG": "v0.1.4-beta.1"}, "beta"),
                ({"RELEASE_TAG": "v0.1.4-alpha.1"}, "alpha"),
                ({"CURSEFORGE_API_TOKEN": ""}, None),
                ({"CURSEFORGE_PROJECT_ID": "../wrong"}, None),
                ({"CURSEFORGE_GAME_VERSION_IDS": "1,invalid"}, None),
                ({"BUILD_COMMIT": "different"}, None),
                ({"MOCK_DIGEST": "sha256:bad"}, None),
                ({"MOCK_DRAFT": "true"}, None),
                ({"MOCK_CURL_FAIL": "1"}, None),
                ({"MOCK_RESPONSE": '{"error":"denied"}'}, None),
            ]
            for changes, release_type in cases:
                with self.subTest(changes=changes):
                    request.unlink(missing_ok=True)
                    result = subprocess.run(
                        ["bash", str(SCRIPT)], env={**environment, **changes},
                        text=True, capture_output=True, timeout=10,
                    )
                    self.assertEqual(result.returncode == 0, release_type is not None, result.stderr)
                    self.assertNotIn("test-token-never-log", result.stdout + result.stderr)
                    if release_type:
                        data = json.loads(request.read_text())
                        self.assertEqual(data["digest"], digest)
                        self.assertEqual(data["metadata"]["releaseType"], release_type)
                        self.assertEqual(data["metadata"]["gameVersions"], [456, 789])
                        self.assertEqual(data["metadata"]["changelog"], 'Notes with "quotes" and a newline\nSecond line.')
                        self.assertIn("file 98765", result.stdout)
                    elif not (changes.get("MOCK_CURL_FAIL") or changes.get("MOCK_RESPONSE")):
                        self.assertFalse(request.exists(), "Invalid input must not upload")
