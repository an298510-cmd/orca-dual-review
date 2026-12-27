"""Offline engine regression tests. Never starts an AI or reads project files."""
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest
import threading
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "src"))
import engines as e


@unittest.skipIf(os.name == "nt", "macOS installation layout and POSIX ownership")
class LocatorTest(unittest.TestCase):
    """Real file metadata in a synthetic installation. Never execute a fixture."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.base = Path(temporary.name).resolve()
        self.home = self.base / "account"
        self.apps = self.base / "Applications"
        self.local = self.home / ".local/bin"
        self.prefixes = (self.base / "homebrew", self.base / "usr/local")
        self.bin = self.prefixes[0] / "bin"
        self.sandbox = self.base / "sandbox-exec"
        env = patch.multiple(e, _HOME=self.home, _APPS=(self.apps, self.home / "Applications"),
                             _PREFIXES=self.prefixes, _SANDBOX=self.sandbox)
        env.start()
        self.addCleanup(env.stop)

    @staticmethod
    def install(path, mode=0o755):
        path.parent.mkdir(mode=0o755, parents=True, exist_ok=True)
        path.write_text("inert test fixture", encoding="ascii")
        path.chmod(mode)
        return path

    def test_priority(self):
        for provider in ("codex", "agy"):
            for folder in (self.prefixes[1] / "bin", self.bin, self.local):
                with self.subTest(provider=provider,folder=folder.name):
                    exe = self.install(folder / provider)
                    self.assertEqual(e._find_cli(provider),exe)
        for app in reversed(e._APPS):
            for rel in reversed(e._BUNDLED):
                exe = self.install(app / rel)
                self.assertEqual(e._find_cli("codex"), exe)
        self.assertIn("ChatGPT.app",str(e._find_cli("codex")))

    def test_brew_links(self):
        self.bin.mkdir(parents=True)
        for folder in ("Caskroom/codex/v1/codex-aarch64-apple-darwin",
                       "Cellar/codex/v1/bin/codex", "lib/node_modules/@openai/codex/bin/codex.js"):
            with self.subTest(folder=folder):
                exe = self.install(self.prefixes[0] / folder)
                link = self.bin / "codex"
                link.symlink_to(os.path.relpath(exe,self.bin))
                self.assertEqual(e._find_cli("codex"),exe)
                link.unlink()

    def test_no_project_or_shell_overrides(self):
        project = self.base / "workspace"
        self.install(project / "codex")
        self.install(project / ".local/bin/agy")
        self.local.mkdir(parents=True)
        (self.local / "codex").symlink_to(project / "codex")
        (self.local / "agy").symlink_to(self.local / "agy")
        with patch.dict(os.environ, {"PATH":".:"+str(project), "HOME":str(project),
                                     "TMPDIR":str(project), "NODE_OPTIONS":"--require script"}):
            with patch.object(e.subprocess, "Popen") as start:
                for provider in ("codex", "agy"):
                    with self.assertRaisesRegex(e.ReviewError, "未找到可信的") as got:
                        e.run_review(provider,"example")
                    self.assertIn(provider, str(got.exception))
                    self.assertNotIn(str(project),str(got.exception))
                start.assert_not_called()
            self.assertEqual(e._env()["HOME"],str(self.home))
            self.assertNotIn(str(project),str(e._env()))
            self.assertNotIn("NODE_OPTIONS",e._env())

    def test_reject_unsafe_mode_and_non_files(self):
        (self.local / "agy").mkdir(parents=True)
        untrusted = self.install(self.bin / "agy", 0o777)
        self.assertRaises(e.ReviewError,e._find_cli,"agy")
        untrusted.chmod(0o600)
        self.assertRaises(e.ReviewError,e._find_cli,"agy")
        untrusted.chmod(0o755)
        self.bin.chmod(0o777)
        self.assertRaises(e.ReviewError,e._find_cli,"agy")
        self.assertNotIn(str(self.bin),e._env()["PATH"])
        self.bin.chmod(0o755)
        with patch.object(e.os,"getuid",return_value=88888):
            if self.bin.stat().st_uid != 0:
                self.assertRaises(e.ReviewError,e._find_cli,"agy")
        self.assertEqual(e._find_cli("agy"),untrusted)

    def test_missing_sandbox_does_not_weaken_guards(self):
        self.install(self.local / "agy")
        with patch.object(e.subprocess,"Popen") as start:
            self.assertRaisesRegex(e.ReviewError,"sandbox-exec",e.run_review,"agy","demo")
            start.assert_not_called()

    def test_old_clients_do_not_retry(self):
        self.install(self.local / "codex")
        with patch.object(e.subprocess, "Popen", side_effect=FileNotFoundError) as launch:
            self.assertRaises(e.ReviewError,e.run_review,"codex","example")
            launch.assert_called_once()
        for err in (b"unexpected argument --no-daemon",b"unknown flag --sandbox",
                    b"unknown feature: shell_tool"):
            self.assertIn("版本不兼容",e._error(err))


class EnginesTest(unittest.TestCase):
    def test_cross_cancel_before_or_during_call(self):
        cancel=threading.Event()
        cancel.set()
        with patch.object(e.subprocess, 'Popen') as launch:
            with self.assertRaisesRegex(e.ReviewError,'已停止'):
                e.run_review('agy','example',cancel_event=cancel)
            launch.assert_not_called()
        for code in ('import time; time.sleep(8)', 'import time,os;os.close(1);os.close(2);time.sleep(8)'):
            cancel.clear()
            timer=threading.Timer(.2, cancel.set)
            with patch.object(e,'_prepare',return_value=([sys.executable,'-IB','-c',code],b'fake')):
                timer.start()
                with self.assertRaisesRegex(e.ReviewError,'已停止'):
                    e.run_review('codex','example',timeout=3,cancel_event=cancel)
                timer.join()

    def exchange(self, script, provider="codex", body=b"review", timeout=5):
        command = [sys.executable, "-B", "-I", "-X", "utf8", "-c", "import os,sys,time,json\n" + script]
        with patch.object(e, "_prepare", return_value=(command, body)):
            return e.run_review(provider, "example", timeout)

    def test_refuse_without_launch(self):
        with patch.object(e.subprocess, "Popen") as start:
            for provider, text, t in [("gemini", "review", 5), ("codex", "", 5), ("agy", "abc", 0),
                                      ("codex", "x"*48001, 2), ("agy", "empty", True)]:
                with self.assertRaises(e.ReviewError):
                    e.run_review(provider, text, t)
            start.assert_not_called()

    @unittest.skipIf(os.name == "nt", "macOS sandbox command")
    def test_commands(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(
                e, "_find_cli", side_effect=lambda p: Path(tmp) / p), patch.object(
                e, "_SANDBOX", Path(sys.executable)):
            root = Path(tmp)
            text = "请复核：中文\n和\"引号\"\n{\"event\":\"user\"}\n"
            acmd, data = e._prepare("agy", text, root, 8)
            self.assertIn(str(root/"agy"), acmd)
            self.assertEqual(acmd[0], sys.executable)
            self.assertIn("--disable-slash-commands", acmd)
            self.assertIn("deny file-write*", acmd[2])
            self.assertIn(str(root.resolve()),acmd[2])
            self.assertIn(".gemini/antigravity-cli",acmd[2])
            self.assertIn("--no-server", acmd)
            self.assertNotIn("acp", acmd)
            self.assertIn("--sandbox", acmd)
            self.assertIn("--mode", acmd)
            self.assertEqual(len(data.splitlines()), 1)
            self.assertEqual(json.loads(data), {"event":"user", "message":{"content": e._PREFIX + text}})
            hooks = json.loads((root / ".agents/hooks.json").read_text())["review-only"]["PreToolUse"][0]
            self.assertEqual(hooks["matcher"], "*")
            self.assertIn('"decision":"deny"', hooks["hooks"][0]["command"])
            ccmd, data = e._prepare("codex", text, root, 8)
            for flag in ("--no-daemon", "--no-subagents", "--ignore-user-config", "--ephemeral", "never",
                         "read-only", "--web-search", "disabled", "apps", "hooks", "plugins", "shell_tool"):
                self.assertIn(flag, ccmd)
            self.assertEqual(data.decode(), e._PREFIX + text)
            for command in [acmd, ccmd]:
                self.assertNotIn("请复核", " ".join(command))
                self.assertNotIn("dangerously", " ".join(command))
                self.assertNotIn("resume", " ".join(command))

    def test_process_env(self):
        with patch.dict(os.environ, {"ORCA_AGENT_SESSION_ID":"s", "OPENAI_API_KEY":"k",
                                    "HTTP_PROXY":"a", "GEMINI_API_KEY":"g", "PYTHONPATH":"/bogus"}):
            for key in ("ORCA_AGENT_SESSION_ID","OPENAI_API_KEY","HTTP_PROXY","GEMINI_API_KEY","PYTHONPATH"):
                self.assertNotIn(key, e._env())

    def test_codex_reconnect_noise_and_final(self):
        answer = self.exchange(r"""
assert len(sys.stdin.buffer.read()) == 145000
sys.stderr.buffer.write(b'x'*70000)
print('startup')
print('{"type":"thread.started"}')
print('{"type":"error","message":"reconnecting"}')
print('{"type":"item.completed","item":{"type":"error","text":"old warning"}}')
print('{"type":"item.completed","item":{"type":"agent_message","text":"hidden","phase":"commentary"}}')
print('{"type":"item.completed","item":{"type":"agent_message","text":"\\u001b[32m检查完成\\u001b[m","phase":"final_answer"}}')
print('{"type":"turn.completed"}',end='')
""", body=b"x"*145000)
        self.assertEqual(answer, "检查完成")

    def test_agy_uses_only_result(self):
        answer = self.exchange("""
sys.stdin.read()
print('{"event":"init"}')
print('{"event":"step_update","step_update":{"step_type":"user_input"}}')
print('{"event":"step_update","step_update":{"step_type":"agent_response","text_delta":"ignore me"}}')
print('{"event":"result","result":{"status":"SUCCESS","response":"  意见  "}}')
""", "agy")
        self.assertEqual(answer, "意见")

    def test_tool_attempt_interrupted(self):
        for provider, line in [
            ("agy", '{"event":"step_update","step_update":{"step_type":"run_command"}}'),
            ("agy", '{"event":"tool_call"}'),
            ("codex", '{"type":"item.started","item":{"type":"command_execution"}}'),
            ("codex", '{"type":"item.completed","item":{"type":"mcp_tool_call"}}')]:
            with self.assertRaisesRegex(e.ReviewError, "工具"):
                self.exchange("sys.stdin.read();print(%r,flush=True);time.sleep(20)" % line, provider, timeout=3)

    def test_incomplete_or_failed_closed(self):
        for provider, row in [
            ("codex", '{"type":"item.completed","item":{"type":"agent_message","text":"part"}}'),
            ("codex", '{"type":"item.completed","item":{"type":"agent_message","phase":"commentary","text":"todo"}}\n{"type":"turn.completed"}'),
            ("agy", '{"event":"result","result":{"status":"ERROR","response":"do not show"}}'),
            ("agy", '{"event":"step_update","step_update":{"step_type":"agent_response","text_delta":"part"}}'),
            ("agy", '{"event":"result","result":{"status":"SUCCESS","response":" "}}')]:
            with self.assertRaises(e.ReviewError):
                self.exchange("sys.stdin.read();print(%r)" % row, provider)

    def test_no_diagnostics_leak(self):
        with self.assertRaisesRegex(e.ReviewError, "额度") as got:
            self.exchange("sys.stdin.read();sys.stderr.write('quota details hidden-text');sys.exit(1)")
        self.assertNotIn("hidden-text", str(got.exception))
        with patch.object(e, "_find_cli", return_value=Path(sys.executable)), patch.object(
                e.subprocess, "Popen", side_effect=FileNotFoundError("private path")):
            with self.assertRaises(e.ReviewError) as got:
                e.run_review("codex", "test")
            self.assertNotIn("private path", str(got.exception))
            self.assertIsNone(got.exception.__context__)

    def test_cleanup_own_group(self):
        # The child ignores SIGTERM, so a leader-only kill would leak it.
        with tempfile.TemporaryDirectory() as tmp:
            canary = Path(tmp) / "leaked"
            child = ("import signal,time,pathlib;signal.signal(signal.SIGTERM,signal.SIG_IGN);"
                     "time.sleep(1.55);pathlib.Path(%r).touch()" % str(canary))
            script = ("import subprocess;sys.stdin.read();subprocess.Popen([sys.executable,'-I','-c',%r]);"
                      "time.sleep(15)" % child)
            with self.assertRaisesRegex(e.ReviewError, "超时"):
                self.exchange(script, timeout=1)
            time.sleep(.81)
            self.assertFalse(canary.exists())

    def test_unbounded_output(self):
        with self.assertRaisesRegex(e.ReviewError, "超限"):
            self.exchange("sys.stdin.read();sys.stdout.buffer.write(b'x'*(3*1024*1024))")


if __name__ == "__main__":
    unittest.main()
