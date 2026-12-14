"""The public demo pack removes its temporary media after failed builds."""
import importlib.util
import json
from pathlib import Path
import shutil
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
import zipfile


SOURCE = Path(__file__).resolve().parents[2] / "scripts/public/demo_pack.py"


@unittest.skipUnless(SOURCE.is_file(), "The public export omits demo generation tooling")
class DemoPack(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        spec = importlib.util.spec_from_file_location("demo_pack", SOURCE)
        cls.demo_pack = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.demo_pack)

    def test_failed_build_removes_temporary_media(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            source = root / "source"
            source.mkdir()
            (source / "session.json").write_text("{}")
            work = root / "temporary-media"

            with patch.object(sys, "argv", [str(SOURCE), str(root / "demo.zip"), str(source)]), \
                    patch.object(self.demo_pack.tempfile, "mkdtemp", return_value=str(work)):
                with self.assertRaises(FileNotFoundError):
                    self.demo_pack.main()

            self.assertFalse(work.exists())

    def test_archive_preserves_comment_role_keys(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            source = self.make_source(root)
            archive = root / "demo.zip"

            self.build(archive, source, root / "work")

            with zipfile.ZipFile(archive) as packed:
                comments = json.loads(packed.read(f"{self.demo_pack.FOLDER}/comments.json"))
            self.assertEqual(comments["comments"][0]["by"], "user")
            self.assertEqual(comments["comments"][0]["replies"][0]["by"], "claude")

    def test_archive_allows_claude_code_in_public_prose(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            source = self.make_source(root)
            (source / "script.md").write_text("Edit this video with Claude Code.")
            archive = root / "demo.zip"

            self.build(archive, source, root / "work")

            with zipfile.ZipFile(archive) as packed:
                script = packed.read(f"{self.demo_pack.FOLDER}/script.md").decode("utf-8")
            self.assertEqual(script, "Edit this video with Claude Code.")

    def make_source(self, root):
        source = root / "source"
        (source / "edits").mkdir(parents=True)
        (source / "thumbnails").mkdir()
        (source / "storyboard").mkdir()
        (source / self.demo_pack.EDIT[0]).write_bytes(b"edit")
        (source / self.demo_pack.COVER[0]).write_bytes(b"cover")
        (source / "session.json").write_text(json.dumps({"createdAt": "2026-10-09T01:00:00Z"}))
        (source / "storyboard/storyboard.json").write_text(json.dumps({"shots": []}))
        return source

    def build(self, archive, source, work):
        def fake_run(*cmd):
            if cmd[0] in ("ffmpeg", "sips"):
                Path(cmd[-1]).write_bytes(b"media")
            elif cmd[0] == "ditto":
                folder, output = Path(cmd[-2]), Path(cmd[-1])
                shutil.make_archive(str(output.with_suffix("")), "zip", folder.parent, folder.name)

        with patch.object(self.demo_pack, "run", side_effect=fake_run), \
                patch.object(self.demo_pack, "transcribe"), \
                patch.object(self.demo_pack.subprocess, "run", return_value=SimpleNamespace(stdout="1.0")):
            self.demo_pack.build(str(archive), str(source), str(work))


if __name__ == "__main__":
    unittest.main()
