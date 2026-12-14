"""Media model calls (make_image, voiceover, make_sfx, make_music) run detached from the chat/MCP/app."""
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import takes_mcp as t  # noqa: E402

SERVER = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "takes_mcp.py"))

# Fake OpenAI image CLI: records its own pid/ppid, optionally waits for a gate file, writes a PNG.
FAKE_IMAGE = r"""
import json, os, sys, time
out = sys.argv[1]
ctrl = os.environ["DETACH_TEST_DIR"]
tag = os.environ.get("DETACH_TEST_TAG", "run")
info = {"pid": os.getpid(), "ppid": os.getppid(), "out": out}
with open(os.path.join(ctrl, f"{tag}.{os.getpid()}.started"), "w") as f:
    json.dump(info, f)
gate = os.environ.get("DETACH_TEST_GATE")
if gate:
    deadline = time.monotonic() + 20
    while not os.path.exists(gate) and time.monotonic() < deadline:
        time.sleep(0.05)
if os.path.exists(os.path.join(ctrl, "fail")):
    print("OpenAI said 429: You have no credits remaining.", file=sys.stderr)
    sys.exit(1)
with open(out, "wb") as f:
    f.write(b"\x89PNG detached")
"""


def wait_until(pred, timeout=10.0, step=0.05):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        val = pred()
        if val:
            return val
        time.sleep(step)
    return None


class DetachedMediaTests(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="takes-detached-media-")
        os.environ["TAKES_ROOT"] = self.root
        self.s = os.path.join(self.root, "Proj", "2026-12-13-demo")
        os.makedirs(self.s, exist_ok=True)
        t.write_meta(self.s, {"title": "Demo", "createdAt": "2026-12-13T00:00:00Z", "named": True, "takes": []})
        self.fake = os.path.join(self.root, "fake_img.py")
        with open(self.fake, "w") as f:
            f.write(FAKE_IMAGE)

    def tearDown(self):
        os.environ.pop("TAKES_ROOT", None)
        shutil.rmtree(self.root, ignore_errors=True)

    def mcp_env(self, extra=None):
        env = dict(os.environ)
        env["TAKES_ROOT"] = self.root
        env["TAKES_IMAGE_CMD"] = json.dumps([sys.executable, self.fake])
        env["TAKES_NO_KEYCHAIN"] = "1"
        env["DETACH_TEST_DIR"] = self.root
        if extra:
            env.update(extra)
        return env

    def test_mcp_make_image_runs_detached_returns_result_and_marks_told(self):
        p = subprocess.Popen(
            [sys.executable, SERVER],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, env=self.mcp_env({"DETACH_TEST_TAG": "normal"}),
        )
        with p:
            req = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                   "params": {"name": "make_image", "arguments": {"session": self.s, "prompt": "A calm studio", "name": "desk"}}}
            p.stdin.write(json.dumps(req) + "\n")
            p.stdin.flush()
            line = p.stdout.readline()
            p.stdin.close()
            p.wait(timeout=10)
        resp = json.loads(line)
        self.assertFalse(resp["result"].get("isError"), resp)
        out = json.loads(resp["result"]["content"][0]["text"])
        self.assertEqual(out["file"], "generated/desk-v1.png")
        self.assertTrue(os.path.isfile(os.path.join(self.s, out["file"])))
        jobs_dir = os.path.join(self.s, "generated", ".jobs")
        jsons = [f for f in os.listdir(jobs_dir) if f.endswith(".json")]
        self.assertEqual(len(jsons), 1)
        jp = os.path.join(jobs_dir, jsons[0])
        with open(jp) as fh:
            job = json.load(fh)
        self.assertEqual(job["status"], "done")
        self.assertEqual(job["file"], "generated/desk-v1.png")
        self.assertNotIn("args", job)
        # Caller received the result synchronously, so .told is set to avoid duplicate JobBoard wakes.
        self.assertTrue(os.path.exists(jp[:-5] + ".told"))
        self.assertFalse(os.path.exists(jp[:-5] + ".lock"))

    def test_detached_worker_survives_sigkill_of_mcp_server_and_leaves_told_unset(self):
        gate = os.path.join(self.root, "go.gate")
        p = subprocess.Popen(
            [sys.executable, SERVER],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, env=self.mcp_env({"DETACH_TEST_TAG": "survive", "DETACH_TEST_GATE": gate}),
        )
        req = {"jsonrpc": "2.0", "id": 2, "method": "tools/call",
               "params": {"name": "make_image", "arguments": {"session": self.s, "prompt": "Studio light", "name": "survive"}}}
        p.stdin.write(json.dumps(req) + "\n")
        p.stdin.flush()

        jobs_dir = os.path.join(self.s, "generated", ".jobs")
        started_marker = wait_until(lambda: next((f for f in os.listdir(self.root) if f.startswith("survive.") and f.endswith(".started")), None))
        self.assertIsNotNone(started_marker, "detached image worker never started")
        jsons = wait_until(lambda: [f for f in os.listdir(jobs_dir) if f.endswith(".json")] if os.path.isdir(jobs_dir) else None)
        self.assertEqual(len(jsons), 1)
        jp = os.path.join(jobs_dir, jsons[0])
        self.assertTrue(t.lock_held(jp[:-5] + ".lock"), "detached worker should hold job lock while running")

        # Kill the MCP server process mid-generation (simulating chat kill or Takes.app restart).
        os.kill(p.pid, signal.SIGKILL)
        p.wait(timeout=5)
        for stream in (p.stdin, p.stdout, p.stderr):
            stream.close()

        # Release the gate: the orphaned worker (parent=launchd) must still finish cleanly.
        open(gate, "w").close()

        def read_done():
            with open(jp) as fh:
                d = json.load(fh)
            return d if d.get("status") == "done" else None

        done = wait_until(read_done, timeout=10.0)
        self.assertIsNotNone(done, "detached worker did not finish after MCP server was killed")
        self.assertEqual(done["file"], "generated/survive-v1.png")
        self.assertTrue(os.path.isfile(os.path.join(self.s, "generated/survive-v1.png")))
        with open(os.path.join(self.s, "generated", ".models.json")) as fh:
            models = json.load(fh)
        self.assertIn("survive-v1.png", models)
        # Because the caller died before getting the answer, .told stays absent so JobBoard announces it.
        self.assertFalse(os.path.exists(jp[:-5] + ".told"))
        self.assertTrue(wait_until(lambda: not t.lock_held(jp[:-5] + ".lock"), timeout=5.0))

    def test_parallel_detached_make_image_calls_claim_distinct_versions(self):
        gate = os.path.join(self.root, "par.gate")
        results = []

        def run_one(idx):
            with subprocess.Popen(
                [sys.executable, SERVER],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                text=True, env=self.mcp_env({"DETACH_TEST_TAG": f"par{idx}", "DETACH_TEST_GATE": gate}),
            ) as p:
                req = {"jsonrpc": "2.0", "id": idx, "method": "tools/call",
                       "params": {"name": "make_image", "arguments": {"session": self.s, "prompt": f"Shot {idx}", "name": "duo"}}}
                p.stdin.write(json.dumps(req) + "\n")
                p.stdin.flush()
                line = p.stdout.readline()
                p.stdin.close()
                p.wait(timeout=10)
            resp = json.loads(line)
            results.append(json.loads(resp["result"]["content"][0]["text"])["file"])

        th1 = threading.Thread(target=run_one, args=(1,))
        th2 = threading.Thread(target=run_one, args=(2,))
        th1.start()
        th2.start()
        both = wait_until(lambda: len([f for f in os.listdir(self.root) if f.startswith("par") and f.endswith(".started")]) == 2)
        self.assertTrue(both, "both parallel workers should start before gate opens")
        open(gate, "w").close()
        th1.join(timeout=10)
        th2.join(timeout=10)
        self.assertEqual(sorted(results), ["generated/duo-v1.png", "generated/duo-v2.png"])
        with open(os.path.join(self.s, "generated", ".models.json")) as fh:
            models = json.load(fh)
        with open(os.path.join(self.s, "generated", ".prompts.json")) as fh:
            prompts = json.load(fh)
        self.assertEqual(sorted(models.keys()), ["duo-v1.png", "duo-v2.png"])
        self.assertEqual(sorted(prompts.keys()), ["duo-v1.png", "duo-v2.png"])

    def test_detached_error_surfaces_to_caller_and_cleans_placeholder(self):
        open(os.path.join(self.root, "fail"), "w").close()
        with subprocess.Popen(
            [sys.executable, SERVER],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, env=self.mcp_env({"DETACH_TEST_TAG": "err", "GEMINI_API_KEY": ""}),
        ) as p:
            req = {"jsonrpc": "2.0", "id": 3, "method": "tools/call",
                   "params": {"name": "make_image", "arguments": {"session": self.s, "prompt": "Will fail", "name": "broken"}}}
            p.stdin.write(json.dumps(req) + "\n")
            p.stdin.flush()
            line = p.stdout.readline()
            p.stdin.close()
            p.wait(timeout=10)
        resp = json.loads(line)
        self.assertTrue(resp["result"].get("isError"))
        self.assertFalse(os.path.exists(os.path.join(self.s, "generated/broken-v1.png")))

    def test_media_job_helpers_cover_all_four_tools(self):
        self.assertEqual(t.media_job_label("make_image", {"name": "hero"}), "Making image: hero")
        self.assertEqual(t.media_job_label("voiceover", {"voice": "The user"}), "Voiceover: The user")
        self.assertEqual(t.media_job_label("make_sfx", {"sound": "whoosh/crisp"}), "Making SFX: whoosh/crisp")
        self.assertEqual(t.media_job_label("make_music", {"name": "bed"}), "Making music: bed")
        self.assertEqual(t.media_job_outputs({"file": "generated/a.png"}), ["generated/a.png"])
        self.assertEqual(t.media_job_outputs({"files": [{"file": "generated/s1.wav"}, {"file": "generated/s2.wav"}]}),
                         ["generated/s1.wav", "generated/s2.wav"])


if __name__ == "__main__":
    unittest.main()
