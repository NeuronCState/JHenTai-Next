import json
from pathlib import Path
import subprocess
import tempfile
import unittest


class UpdateStableTest(unittest.TestCase):
    def test_version_build_and_prerelease_precedence(self):
        stable = "https://github.com/owner/repo/releases/download/v1.0.0/JHenTai-Next_1.0.0+1.ipa"
        prerelease = stable.replace("/v1.0.0/", "/v1.1.0-pre.3/")
        with tempfile.TemporaryDirectory() as work:
            release = Path(work) / "release.json"
            release.write_text(json.dumps({"publishedAt": "2026-01-01T00:00:00Z", "body": "Release notes"}))
            cases = [
                ("1.0.0", "1", prerelease, "1.0.0", "1", True),
                ("1.0.0", "1", stable, "1.0.0", "1", False),
                ("1.0.0", "2", prerelease, "1.0.0", "1", False),
                ("1.0.0", "1", stable, "1.0.0", "2", True),
                ("8.10.0", "1", stable, "8.9.9", "100", False),
                ("8.9.9", "100", stable, "8.10.0", "1", True),
            ]
            for current_version, current_build, pinned_url, version, build, changed in cases:
                with self.subTest(current=(current_version, current_build, pinned_url), candidate=(version, build)):
                    source = {"apps": [{"versions": [{
                        "version": current_version, "buildVersion": current_build, "downloadURL": pinned_url
                    }]}]}
                    completed = subprocess.run([
                        "jq", "--arg", "version", version, "--arg", "build", build,
                        "--arg", "url", stable, "--argjson", "size", "123",
                        "--slurpfile", "release", str(release),
                        "-f", str(Path(__file__).with_name("update-stable.jq")),
                    ], input=json.dumps(source), text=True, capture_output=True, check=True)
                    updated = json.loads(completed.stdout)
                    if changed:
                        self.assertEqual(updated["apps"][0]["versions"][0]["downloadURL"], stable)
                        self.assertEqual(updated["apps"][0]["versions"][0]["buildVersion"], build)
                    else:
                        self.assertEqual(updated, source)


if __name__ == "__main__":
    unittest.main()
