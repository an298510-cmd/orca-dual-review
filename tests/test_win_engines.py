"""Offline Windows CLI fixtures. No model binary, network access or credentials."""
import contextlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import types
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "src"))
import engines as e
import win_engines as w


class WindowsFixtures(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="dual test-中文-")
        self.addCleanup(w.cleanup, tmp)
        self.root = Path(tmp.name).resolve()
        self.paths = {name: self.root / name for name in ("home", "local", "roaming", "windows")}
        for path in self.paths.values():
            path.mkdir()
        self.win = contextlib.ExitStack()
        self.addCleanup(self.win.close)
        self.win.enter_context(patch.object(w, "folders", return_value=self.paths))
        self.win.enter_context(patch.object(e, "os", types.SimpleNamespace(name="nt")))
        self.win.enter_context(patch.object(e, "win_engines", w, create=True))

    @staticmethod
    def install(path):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"not executable")
        return path

    def test_standard_installations(self):
        for provider, location in [
            ("codex", "roaming/npm/node_modules/@openai/codex/vendor/x86_64-pc-windows-msvc/codex/codex.exe"),
            ("codex", "roaming/npm/node_modules/@openai/codex-win32-arm64/vendor/aarch64-pc-windows-msvc/bin/codex.exe"),
            ("codex", "roaming/npm/node_modules/@openai/codex/node_modules/@openai/codex-win32-x64/vendor/x86_64-pc-windows-msvc/bin/codex.exe"),
            ("codex", "home/.codex/packages/standalone/current/bin/codex.exe"),
            ("codex", "local/Programs/OpenAI/Codex/bin/codex.exe"),
            ("agy", "local/agy/bin/agy.exe"),
        ]:
            with self.subTest(location=location):
                path = self.install(self.root / location)
                self.assertEqual(e._find_cli(provider), path)
                path.unlink()

    def test_no_workspace_or_script_shims(self):
        for suffix in ("cmd", "bat", "ps1", "js"):
            self.install(self.root / ("roaming/npm/codex." + suffix))
        exe = self.install(self.root / "project/codex.exe")
        self.install(self.root / "project/agy.exe")
        with patch.dict(os.environ, {"PATH": str(exe.parent), "USERPROFILE": str(exe.parent),
                                     "APPDATA": str(exe.parent), "LOCALAPPDATA": str(exe.parent)}):
            for provider in ("codex", "agy", "other"):
                self.assertRaises(e.ReviewError, e._find_cli, provider)
            with patch.object(Path, "resolve", return_value=exe):
                self.assertRaises(e.ReviewError, e._find_cli, "codex")
            self.assertNotIn(str(exe.parent), str(e._env()))

    def test_visible_bin_junction_scope(self):
        releases = self.paths["home"] / ".codex/packages/standalone/releases"
        expected = self.install(releases / "0.123.4-x86_64-pc-windows-msvc/bin/codex.exe")
        with patch.object(Path, "resolve", return_value=expected):
            self.assertEqual(e._find_cli("codex"), expected)
            self.assertRaises(e.ReviewError, e._find_cli, "agy")
        for target in ("checkout/bin/codex.exe", "1-aarch64-pc-windows-msvc/shims/codex.exe"):
            bad = self.install(releases / target)
            with patch.object(Path, "resolve", return_value=bad):
                self.assertRaises(e.ReviewError, e._find_cli, "codex")

    def test_minimal_environment(self):
        with patch.dict(os.environ, {"PATH": "project", "HOME": "bogus", "NODE_OPTIONS": "bad",
                                     "ORCA_AGENT_SESSION_ID": "private", "OPENAI_API_KEY": "private",
                                     "TEMP": "workspace", "GEMINI_API_KEY": "private"}):
            env = w.environment(self.root)
            self.assertEqual(env["TEMP"], str(self.root))
            self.assertEqual(env["HOME"], str(self.paths["home"]))
            self.assertIn("System32", env["PATH"])
            self.assertNotIn("project", env["PATH"])
            for key in ("ORCA_AGENT_SESSION_ID", "NODE_OPTIONS", "OPENAI_API_KEY", "GEMINI_API_KEY"):
                self.assertNotIn(key, env)

    def test_text_only_policies(self):
        agy = self.install(self.root / "local/agy/bin/agy.exe")
        codex = self.install(self.root / "local/Programs/OpenAI/Codex/bin/codex.exe")
        text = '复杂引号 " %PATH% & <file>\n第二行'
        args, data = e._prepare("agy", text, self.root, 22)
        self.assertEqual(args[0], str(agy))
        self.assertEqual(json.loads(data)["message"]["content"], e._PREFIX + text)
        self.assertEqual(len(data.splitlines()), 1)
        self.assertNotIn("复杂引号", str(args))
        for flag in ("--sandbox", "--disable-slash-commands", "--mode", "plan", "--no-server", "22s"):
            self.assertIn(flag, args)
        policy = json.loads(args[args.index("--settings") + 1])
        self.assertEqual(policy["toolPermission"], "strict")
        self.assertEqual(set(policy["permissions"]["deny"]), {
            "command(*)", "unsandboxed(*)", "read_file(*)", "write_file(*)",
            "mcp(*)", "execute_url(*)", "read_url(*)"})
        denial = self.root / "review-deny.json"
        self.assertEqual(json.loads(denial.read_bytes())["decision"], "deny")
        self.assertIn(denial.name, (self.root / ".agents/hooks.json").read_text(encoding="utf-8"))
        args, data = e._prepare("codex", text, self.root, 22)
        self.assertEqual(args[0], str(codex))
        self.assertNotIn("复杂引号", str(args))
        self.assertEqual(data.decode(), e._PREFIX + text)
        for flag in ("--sandbox", "read-only", "never", "--no-daemon", "--ignore-user-config",
                     "--no-subagents", "--ephemeral", "disabled", "shell_tool", "hooks", "apps"):
            self.assertIn(flag, args)

    def call(self, script, assignment_failure=False):
        canary = self.root / "started"
        code = "import pathlib,sys,json; pathlib.Path('started').touch()\n" + script

        @contextlib.contextmanager
        def fake_job():
            def attach(pid):
                self.assertGreater(pid, 0)
                if assignment_failure:
                    time.sleep(.2)
                    raise e.ReviewError("模拟任务绑定失败")
            yield attach

        # Exercise the real job on Windows so failure also reaps descendants.
        with contextlib.ExitStack() as stack:
            if os.name != "nt" or assignment_failure:
                stack.enter_context(patch.object(w, "_job", fake_job))
            if os.name != "nt":
                gate = "import subprocess;subprocess.CREATE_NO_WINDOW=0\n" + w._GATE
                stack.enter_context(patch.object(w, "_GATE", gate))
                stack.enter_context(patch.object(subprocess, "CREATE_NO_WINDOW", 0, create=True))
            try:
                return w.exchange([sys.executable, "-IB", "-X", "utf8", "-c", code], self.root, "agy",
                                  b"x" * 145000, time.monotonic() + 7, None)
            finally:
                self.assertEqual(canary.exists(), not assignment_failure)

    def test_cleanup_retries_only_transient_locks_and_surfaces_failure(self):
        busy = PermissionError()
        busy.winerror = 32
        tmp = Mock()
        tmp.name = self.root / "detached"
        tmp.name.mkdir()
        with patch.object(w.time, "sleep"):
            tmp.cleanup.side_effect = [busy, busy, None]
            w.cleanup(tmp)
            self.assertEqual(tmp.cleanup.call_count, 3)
            self.assertFalse(tmp.name.exists())
            tmp.cleanup.side_effect = busy
            self.assertRaises(PermissionError, w.cleanup, tmp)
            self.assertEqual(tmp.cleanup.call_count, 9)
            tmp.cleanup.side_effect = OSError()
            self.assertRaises(OSError, w.cleanup, tmp)
            self.assertEqual(tmp.cleanup.call_count, 10)

    def test_guard_fails_before_cli_start(self):
        with self.assertRaisesRegex(e.ReviewError, "绑定失败"):
            self.call("sys.exit(1)", assignment_failure=True)

    def test_gated_binary_pipes(self):
        result = self.call("""
sys.stderr.buffer.write(b'x' * 80000)
assert sys.stdin.buffer.read() == b'x' * 145000
print(json.dumps({'event':'result','result':{'status':'SUCCESS','response':'收到'}},ensure_ascii=False),end='')
""")
        self.assertEqual(result, "收到")

    def test_gated_reject_tools_and_oversized_output(self):
        with self.assertRaisesRegex(e.ReviewError, "工具"):
            self.call("sys.stdin.buffer.read(); print(json.dumps({'event':'tool_call'}))")
        with self.assertRaisesRegex(e.ReviewError, "超限"):
            self.call("sys.stdin.buffer.read(); sys.stdout.buffer.write(b'x'*(3*1024*1024))")


@unittest.skipUnless(os.name == "nt", "Windows system calls")
class NativeWindows(unittest.TestCase):
    def test_real_known_folders(self):
        self.assertEqual(set(w.folders()), {"home", "roaming", "local", "windows"})
        self.assertTrue(all(path.is_dir() and path.is_absolute() for path in w.folders().values()))

    def test_job_not_shared_across_calls(self):
        # Exercise the actual Windows job APIs on a harmless child, with no CLI.
        def launch():
            return subprocess.Popen([sys.executable, "-IB", "-c", "import time; time.sleep(6)"],
                                    creationflags=subprocess.CREATE_NO_WINDOW)
        with launch() as first, launch() as second:
            with w._job() as keep:
                keep(first.pid)
                with w._job() as release:
                    release(second.pid)
                    self.assertIsNone(second.poll())
                second.wait(timeout=2)
                self.assertIsNone(first.poll())
            first.wait(timeout=2)


if __name__ == "__main__":
    unittest.main()
