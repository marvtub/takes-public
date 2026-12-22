"""The public installer is not published before a trusted current download exists."""
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

RELEASE = Path(__file__).resolve().parents[2] / "scripts/public/release.sh"
PIN = "73626d901fb7862b9af4bd4ef373befc587321fc719ae06e3ee2c994ae66e04b"


@unittest.skipUnless(RELEASE.exists(), "The public export omits release tooling")
class ReleaseDownload(unittest.TestCase):
    def run_release(self, signature, identity=True, verify_ok=False, first=False, latest="v2026.11.11"):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            home, source, template, public, commands = [root / p for p in ("home", "takes", "template", "takes-public", "bin")]
            for path in (home, source, template / "scripts/public", public / ".git", commands):
                path.mkdir(parents=True)
            marker = public / "unchanged"
            marker.write_bytes(b"existing public repository")
            calls = root / "calls"
            calls.touch()
            (template / "scripts/public/export.py").write_text('''import os, sys
if "--check-notes" in sys.argv:
    print("### Fixes\\n- Fixture")
else:
    with open(os.environ["TEST_CALLS"], "a") as out: out.write("PUBLIC_EXPORT\\n")
    print("Clean: fixture")
''')
            (template / "scripts/public/notarize.py").write_text(
                'import os, sys\nopen(os.environ["TEST_CALLS"], "a").write("NOTARIZE " + sys.argv[1] + "\\n")\n'
                'sys.exit(0 if os.environ["TEST_FIRST"] else 1)\n')
            (template / "scripts/public/mcpb.py").write_text('pass\n')
            build = public / "build.sh"
            build.write_text('#!/bin/bash\nmkdir -p build.noindex/Takes.app\ntouch build.noindex/Takes.app/marker\n')
            build.chmod(0o755)
            # Dummy paths for the mocked new-artifact gate; never a real keychain or key.
            for relative in ("Library/Keychains/takes-signing.keychain-db", ".config/takes/keychain-pass"):
                path = home / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                path.touch()

            def command(name, body):
                path = commands / name
                path.write_text(body)
                path.chmod(0o755)

            # Keep fresh fixture homes from initializing macOS's unrelated Python installation.
            command("python3", '#!/bin/bash\nexec "$TEST_PYTHON" "$@"\n')
            command("git", '''#!/usr/bin/env python3
import os, shutil, sys
from pathlib import Path
args = sys.argv[1:]
with open(os.environ["TEST_CALLS"], "a") as out: out.write("git " + " ".join(args) + "\\n")
if "worktree" in args and "add" in args:
    shutil.copytree(os.environ["TEST_TEMPLATE"], args[-2])
''')
            command("gh", '''#!/bin/bash
echo "gh $*" >> "$TEST_CALLS"
case "$*" in
  *releases/latest*) echo "$TEST_LATEST" ;;
  "release create "*) echo https://x.test/release ;;
  *) exit 1 ;;
esac
''')
            command("curl", '''#!/bin/bash
echo "curl $*" >> "$TEST_CALLS"
[[ $TEST_SIGNATURE != missing ]] || exit 22
while (( $# )); do
  if [[ $1 == -o ]]; then
    if [[ $TEST_FIRST && $TEST_SIGNATURE != stale ]]; then printf 'new image' > "$2"; else printf 'download' > "$2"; fi
    exit 0
  fi
  shift
done
exit 1
''')
            command("codesign", '''#!/bin/bash
echo "codesign $*" >> "$TEST_CALLS"
target=${!#}
if [[ $target == *current-public.dmg ]]; then
  [[ $TEST_SIGNATURE != unsigned ]] || exit 1
  for arg in "$@"; do
    if [[ $arg == -R=* ]]; then [[ $TEST_SIGNATURE == developer-id ]]; exit; fi
  done
  if [[ $1 == --display ]]; then
    for arg in "$@"; do
      if [[ $arg == --extract-certificates=* ]]; then
        printf '%s' "$TEST_SIGNATURE" > "${arg#*=}0"
        exit 0
      fi
    done
    exit 1
  fi
  exit 0
fi
if [[ $1 == --verify ]]; then echo NEW_ARTIFACT_GATE >> "$TEST_CALLS"; [[ -n $TEST_VERIFY_OK ]] || exit 23; fi
exit 0
''')
            command("shasum", '#!/bin/bash\nif [[ $TEST_SIGNATURE == trusted ]]; then echo "' + PIN + '  ${!#}"; else echo "wrong  ${!#}"; fi\n')
            # The Apple signing check before the export: a Developer ID and a working notary profile.
            command("security", '#!/bin/bash\n[[ -z $TEST_IDENTITY ]] || echo \'  1) ABC "Developer ID Application: Test (6WKMXP8G64)"\'\n')
            command("xcrun", '#!/bin/bash\necho "xcrun $*" >> "$TEST_CALLS"\n')
            command("uvx", '''#!/bin/bash
mkdir -p scripts/public/dmg
printf day > scripts/public/dmg/background.tiff
printf night > scripts/public/dmg/background-night.tiff
printf 'new image' > "${!#}"
''')
            command("hdiutil", '''#!/bin/bash
if [[ $1 == attach ]]; then
  mnt=${@: -2:1}
  mkdir -p "$mnt/Takes.app"
  touch "$mnt/Takes.app/marker"
  if [[ ${!#} == *Night.dmg ]]; then printf night; else printf day; fi > "$mnt/.background.tiff"
fi
''')
            command("spctl", '#!/bin/bash\nexit 0\n')
            command("caffeinate", '#!/bin/bash\nshift; exec "$@"\n')
            env = os.environ | {
                "HOME": str(home), "TAKES_REPO": str(source),
                "PATH": f"{commands}:/usr/bin:/bin:/usr/sbin:/sbin",
                "TEST_CALLS": str(calls), "TEST_SIGNATURE": signature,
                "TEST_TEMPLATE": str(template), "TEST_PYTHON": sys.executable,
                "TEST_IDENTITY": "1" if identity else "",
                "TEST_VERIFY_OK": "1" if verify_ok else "",
                "TEST_FIRST": "1" if first else "", "TEST_LATEST": latest,
            }
            args = ["--first-signed"] if first else []
            result = subprocess.run(["/bin/bash", str(RELEASE), *args], env=env, text=True,
                                    capture_output=True, timeout=60)  # 10 s timed out at Mac load 50 (2026-11-18)
            self.assertEqual(marker.read_bytes(), b"existing public repository")
            return result, calls.read_text(), str(public)

    def test_untrusted_current_download_stops_before_any_public_change(self):
        for signature in ("missing", "unsigned", "wrong"):
            with self.subTest(signature=signature):
                result, calls, public = self.run_release(signature)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("coordinated signing bootstrap", result.stderr)
                self.assertNotIn("PUBLIC_EXPORT", calls)
                self.assertNotIn(f"git -C {public}", calls)
                self.assertNotIn("NEW_ARTIFACT_GATE", calls)

    def test_trusted_current_download_reaches_the_new_artifact_signature_gate(self):
        # "trusted": the older self-made certificate; "developer-id": a notarized release.
        for signature in ("trusted", "developer-id"):
            with self.subTest(signature=signature):
                result, calls, public = self.run_release(signature)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("The signed app does not verify", result.stderr)
                self.assertIn("PUBLIC_EXPORT", calls)
                self.assertIn("NEW_ARTIFACT_GATE", calls)
                # Nothing public before the download is signed and notarized.
                self.assertNotIn(f"git -C {public} push", calls)
                self.assertLess(calls.index("current-public.dmg"), calls.index("PUBLIC_EXPORT"))
                self.assertLess(calls.index("notarytool history"), calls.index("PUBLIC_EXPORT"))
                # The app itself, not only the signing probe, gets the hardened runtime.
                self.assertTrue(any("--options runtime" in line and line.endswith("Takes.app")
                                    for line in calls.splitlines()), calls)
                self.assertNotIn("NOTARIZE ", calls)

    def test_first_signed_release_checks_live_bytes_before_the_installer_moves(self):
        for signature in ("developer-id", "stale", "missing", "unsigned", "wrong"):
            with self.subTest(signature=signature):
                result, calls, public = self.run_release(signature, first=True, verify_ok=True)
                self.assertIn("--verify-tag", calls, result.stderr)
                tag = calls.index(f"git -C {public} push -q origin HEAD:refs/tags/")
                self.assertLess(calls.rindex("NOTARIZE "), tag)
                self.assertLess(tag, calls.index("gh release create"))
                self.assertLess(calls.index("gh release create"), calls.index("curl "))
                push = f"git -C {public} push -q origin HEAD:main"
                if signature == "developer-id":
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertLess(calls.rindex("current-public.dmg"), calls.index(push))
                else:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertNotIn(push, calls)
                    self.assertNotIn("Released:", result.stdout)

    def test_first_signed_cannot_run_again_after_november(self):
        result, calls, public = self.run_release("developer-id", first=True, verify_ok=True, latest="v2026.12.13")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn(f"git -C {public} push", calls)
        self.assertNotIn("gh release create", calls)

    def test_apple_refusing_the_app_leaves_nothing_public(self):
        result, calls, public = self.run_release("developer-id", verify_ok=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Apple did not accept the app", result.stderr)
        self.assertIn("NOTARIZE ", calls)
        self.assertNotIn(f"git -C {public} push", calls)

    def test_missing_developer_id_stops_before_any_public_change(self):
        result, calls, public = self.run_release("trusted", identity=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Developer ID Application certificate is not in the keychain", result.stderr)
        self.assertNotIn("PUBLIC_EXPORT", calls)
        self.assertNotIn(f"git -C {public}", calls)


if __name__ == "__main__":
    unittest.main()
