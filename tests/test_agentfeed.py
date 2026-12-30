"""Runs the real feed with a throwaway home folder and sends it events through the
exact hook commands it installs. python3 tests/test_agentfeed.py"""
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest

SCRIPT = os.path.join(os.path.dirname(__file__), "..", "app", "agentfeed.py")


class Feed(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        home = self.tmp.name
        self.claude = os.path.join(home, ".claude", "settings.json")
        self.codex = os.path.join(home, ".codex", "hooks.json")
        self.data = os.path.join(home, "data")
        for path in (self.claude, self.codex):
            os.makedirs(os.path.dirname(path))
        self.original = {"model": "x", "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say hi"}]}]}}
        with open(self.claude, "w") as f:
            json.dump(self.original, f)
        self.env = dict(os.environ, HOME=home, AGENTBOARD_DATA=self.data, AGENTBOARD_PORT="4791", NO_PROXY="127.0.0.1")
        for name in ("CLAUDE_CONFIG_DIR", "CODEX_HOME"):
            self.env.pop(name, None)

    def tearDown(self):
        self.tmp.cleanup()

    def feed(self, *args):
        return subprocess.run([sys.executable, SCRIPT, *args], env=self.env, capture_output=True, text=True)

    def load(self, path):
        with open(path) as f:
            return json.load(f)

    def test_install_is_repeatable_and_reversible(self):
        self.feed("install")
        first = self.load(self.claude)
        self.feed("install")
        self.assertEqual(self.load(self.claude), first)
        self.assertEqual(json.loads(self.feed("status").stdout), {"claude": True, "chatgpt": True})
        self.feed("uninstall", "chatgpt")
        self.assertEqual(json.loads(self.feed("status").stdout), {"claude": True, "chatgpt": False})
        self.feed("uninstall")
        self.assertEqual(self.load(self.claude), self.original)

    def test_broken_settings_are_left_alone(self):
        with open(self.claude, "w") as f:
            f.write("{ not json")
        self.assertNotEqual(self.feed("install").returncode, 0)
        with open(self.claude) as f:
            self.assertEqual(f.read(), "{ not json")
        self.assertFalse(os.path.exists(self.codex))

    def test_events_become_state(self):
        self.feed("install")
        server = subprocess.Popen([sys.executable, SCRIPT, "serve"], env=self.env, stdout=subprocess.PIPE, text=True)
        try:
            self.assertEqual(server.stdout.readline().strip(), "READY")

            def send(path, **event):
                command = self.load(path)["hooks"][event["hook_event_name"]][-1]["hooks"][0]["command"]
                return subprocess.run(["sh", "-c", command], input=json.dumps(event), env=self.env,
                                      capture_output=True, text=True).stdout
            one, two = dict(session_id="1", cwd="/x/web"), dict(session_id="1", cwd="/x/firmware")
            self.assertEqual(send(self.claude, hook_event_name="UserPromptSubmit", prompt="fix it", **one), "")
            self.assertEqual(send(self.codex, hook_event_name="UserPromptSubmit", prompt="port it", **two).strip(), "{}")
            send(self.codex, hook_event_name="PermissionRequest", tool_name="Bash", tool_input={"command": "make"}, **two)
            time.sleep(3)
            state = self.load(os.path.join(self.data, "state.json"))
            self.assertEqual([(s["source"], s["project"], s["status"]) for s in state["sessions"]],
                             [("chatgpt", "firmware", "needs"), ("claude", "web", "working")])
            self.assertEqual(state["sessions"][0]["detail"], "Allow Bash: make?")
            send(self.codex, hook_event_name="PostToolUse", tool_name="Bash", **two)
            send(self.claude, hook_event_name="SessionEnd", **one)
            time.sleep(3)
            state = self.load(os.path.join(self.data, "state.json"))
            self.assertEqual(len(state["sessions"]), 1)
            self.assertEqual(state["today"]["blocks"], 1)
            self.assertGreater(state["today"]["blocked_s"], 1)
        finally:
            server.kill()
            server.wait()
            server.stdout.close()


if __name__ == "__main__":
    unittest.main()
