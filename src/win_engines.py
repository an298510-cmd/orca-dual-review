"""Windows side of the text-only review bridge. No shell or project PATH."""
import contextlib
import ctypes
from ctypes import wintypes as wt
from functools import lru_cache
import os
from pathlib import Path
import queue
import re
import shutil
import subprocess
import sys
import sysconfig
import tempfile
import threading
import time

import engines


@lru_cache(maxsize=1)
def folders():
    """Use the interactive account's shell folders, not chat-provided variables."""
    api = ctypes.WinDLL("shell32", use_last_error=True).SHGetFolderPathW
    api.argtypes = (wt.HWND, ctypes.c_int, wt.HANDLE, wt.DWORD, wt.LPWSTR)
    api.restype = ctypes.c_long
    result = {}
    for name, csidl in (("home", 0x28), ("local", 0x1c), ("roaming", 0x1a), ("windows", 0x24)):
        value = ctypes.create_unicode_buffer(260)
        if api(None, csidl, None, 0, value) != 0:
            raise OSError("Windows 用户目录不可用。")
        path = Path(value.value).resolve(strict=True)
        if not path.is_absolute() or len(path.drive) != 2 or not path.is_dir():
            raise OSError("双审仅支持本机 Windows 用户目录。")
        result[name] = path
    return result


def _locations(provider, paths):
    local, home = paths["local"], paths["home"]
    if provider == "agy":
        yield local / "agy/bin/agy.exe"
        yield home / ".local/bin/agy.exe"
        return
    yield local / "Programs/OpenAI/Codex/bin/codex.exe"
    current = home / ".codex/packages/standalone/current"
    yield current / "bin/codex.exe"
    yield current / "codex.exe"
    yield home / ".local/bin/codex.exe"
    # Official npm packages contain a native executable. Bypass .cmd/.ps1
    # entirely and accept both nested and hoisted platform dependencies.
    npm = paths["roaming"] / "npm/node_modules/@openai"
    package = npm / "codex"
    architectures = (("x64", "x86_64"), ("arm64", "aarch64"))
    if sysconfig.get_platform() == "win-arm64":
        architectures = architectures[::-1]
    for name, arch in architectures:
        platform = "codex-win32-" + name
        for root in (package / "node_modules/@openai" / platform, npm / platform, package):
            vendor = root / "vendor" / (arch + "-pc-windows-msvc")
            yield vendor / "bin/codex.exe"
            yield vendor / "codex/codex.exe"


def _installed_release(path, home):
    # The official standalone installer uses a pair of directory junctions.
    # Only follow them into an actual version of the same user installation.
    releases = home / ".codex/packages/standalone/releases"
    if not path.is_relative_to(releases):
        return False
    parts = path.relative_to(releases).parts
    return (parts[1:] in (("bin", "codex.exe"), ("codex.exe",))
            and re.fullmatch(r"v?[0-9][a-zA-Z0-9.+-]*-(x86_64|aarch64)-pc-windows-msvc", parts[0]))


def find_cli(provider):
    if provider not in ("codex", "agy"):
        raise engines.ReviewError("不支持该审查入口。")
    paths = folders()
    candidates = tuple(_locations(provider, paths))
    for candidate in candidates:
        try:
            exe = candidate.resolve(strict=True)
            if exe not in candidates and not (provider == "codex" and _installed_release(exe, paths["home"])):
                continue
            if exe.is_file() and exe.suffix.lower() == ".exe":
                return exe
        except (OSError, RuntimeError):
            continue
    if provider == "agy":
        raise engines.ReviewError(r"未找到可信的反重力 CLI。请检查 %LOCALAPPDATA%\agy\bin\agy.exe 并登录。")
    raise engines.ReviewError("未找到可信的 Codex CLI。请使用 Windows 官方安装程序或 npm 默认全局目录安装并登录。")


def environment(root=None):
    paths = folders()
    home, windows = paths["home"], paths["windows"]
    system = windows / "System32"
    scratch = str(root or paths["local"] / "Temp")
    return {
        "SystemRoot": str(windows), "WINDIR": str(windows), "COMSPEC": str(system / "cmd.exe"),
        "PATH": str(system) + ";" + str(windows), "PATHEXT": ".EXE;.COM",
        "HOME": str(home), "USERPROFILE": str(home), "HOMEDRIVE": home.drive,
        "HOMEPATH": str(home)[len(home.drive):], "APPDATA": str(paths["roaming"]),
        "LOCALAPPDATA": str(paths["local"]), "TEMP": scratch, "TMP": scratch,
        "NO_COLOR": "1", "TERM": "dumb", "AGY_CLI_DISABLE_AUTO_UPDATE": "true",
    }


def agy_policy(root):
    # A terminal sandbox is not available on all Windows builds. Disable tools
    # independently using the CLI's session-only permission rules. Never retry
    # a rejected policy with weaker flags. The optional workspace hook prints
    # a fixed denial, regardless of the input or the user's shell syntax.
    (root / "review-deny.json").write_bytes(b'{"decision":"deny","reason":"text review only"}\n')
    settings = {
        "toolPermission": "strict",
        "permissions": {"deny": [
            "read_file(*)", "write_file(*)", "command(*)", "unsandboxed(*)",
            "read_url(*)", "execute_url(*)", "mcp(*)",
        ]},
    }
    return "findstr.exe . review-deny.json", settings


def cleanup(tmp):
    """A Windows handle may outlive process exit by a few scheduler ticks."""
    for delay in (.02, .04, .08, .16, .32, None):
        try:
            tmp.cleanup()
            # Early Python releases detach the finalizer on the first call,
            # even on failure. Later cleanup() calls may become a no-op.
            try:
                os.lstat(tmp.name)
            except FileNotFoundError:
                return
            shutil.rmtree(tmp.name)
            return
        except OSError as error:
            if delay is None or getattr(error, "winerror", None) not in (5, 32, 33):
                raise
            time.sleep(delay)


@contextlib.contextmanager
def workspace():
    tmp = tempfile.TemporaryDirectory(prefix="orca-review-", dir=folders()["local"])
    try:
        yield tmp.name
    finally:
        try:
            cleanup(tmp)
        except OSError:
            raise engines.ReviewError("审查临时目录清理失败，请检查 Windows 文件占用与权限。") from None


@contextlib.contextmanager
def _job():
    """Kill only this invocation's descendants when our last job handle closes."""
    class BasicLimits(ctypes.Structure):
        _fields_ = [("per_process", ctypes.c_int64), ("per_job", ctypes.c_int64),
                    ("flags", wt.DWORD), ("min_working_set", ctypes.c_size_t),
                    ("max_working_set", ctypes.c_size_t), ("active", wt.DWORD),
                    ("affinity", ctypes.c_size_t), ("priority", wt.DWORD), ("scheduling", wt.DWORD)]

    class ExtendedLimits(ctypes.Structure):
        _fields_ = [("basic", BasicLimits), ("io_counters", ctypes.c_uint64 * 6),
                    ("memory_limits_and_peaks", ctypes.c_size_t * 4)]

    class Accounting(ctypes.Structure):
        _fields_ = [("times", ctypes.c_int64 * 4), ("faults", wt.DWORD), ("total", wt.DWORD),
                    ("active", wt.DWORD), ("terminated", wt.DWORD)]

    kernel = ctypes.WinDLL("kernel32", use_last_error=True)

    def api(name, result, *args):
        fn = getattr(kernel, name)
        fn.argtypes, fn.restype = args, result
        return fn

    create = api("CreateJobObjectW", wt.HANDLE, wt.LPVOID, wt.LPCWSTR)
    configure = api("SetInformationJobObject", wt.BOOL, wt.HANDLE, ctypes.c_int, wt.LPVOID, wt.DWORD)
    assign = api("AssignProcessToJobObject", wt.BOOL, wt.HANDLE, wt.HANDLE)
    query = api("QueryInformationJobObject", wt.BOOL, wt.HANDLE, ctypes.c_int, wt.LPVOID, wt.DWORD, wt.LPVOID)
    terminate = api("TerminateJobObject", wt.BOOL, wt.HANDLE, wt.UINT)
    open_process = api("OpenProcess", wt.HANDLE, wt.DWORD, wt.BOOL, wt.DWORD)
    close = api("CloseHandle", wt.BOOL, wt.HANDLE)
    job = create(None, None)
    if not job:
        raise engines.ReviewError("无法创建 Windows 审查任务，已停止。")
    try:
        limits = ExtendedLimits()
        limits.basic.flags = 0x2000  # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        if not configure(job, 9, ctypes.byref(limits), ctypes.sizeof(limits)):
            raise engines.ReviewError("无法配置 Windows 任务清理，已停止。")

        def attach(pid):
            handle = open_process(0x0101, False, pid)  # PROCESS_SET_QUOTA | PROCESS_TERMINATE
            if not handle:
                raise engines.ReviewError("无法打开 Windows 审查进程，已停止。")
            try:
                if not assign(job, handle):
                    raise engines.ReviewError("无法隔离 Windows 审查进程树，已停止。")
            finally:
                close(handle)

        def active():
            counters = Accounting()
            if not query(job, 1, ctypes.byref(counters), ctypes.sizeof(counters), None):
                raise engines.ReviewError("无法确认 Windows 审查进程是否已结束。")
            return counters.active

        try:
            yield attach
        finally:
            # Closing a job handle alone does not wait for its children to
            # release their current directories. Drain the entire job first.
            if active():
                if not terminate(job, 1):
                    raise engines.ReviewError("Windows 审查进程清理失败。")
                limit = time.monotonic() + 2
                while active():
                    if time.monotonic() >= limit:
                        raise engines.ReviewError("等待 Windows 审查进程释放文件超时。")
                    time.sleep(.01)
    finally:
        close(job)


# A trusted Python helper waits for one byte before starting the CLI. Even a
# fast CLI cannot create children before it belongs to our job. If the parent
# exits before attaching, stdin reaches EOF and nothing runs. The prompt stays
# in the pipe, never the process command line. No shell or extra executable.
_GATE = """
import os, subprocess, sys
if os.read(0, 1) != b'!':
    sys.exit(2)
sys.exit(subprocess.call(sys.argv[1:], stdin=sys.stdin, stdout=sys.stdout, stderr=sys.stderr,
                         creationflags=subprocess.CREATE_NO_WINDOW))
"""


def exchange(cmd, root, provider, body, deadline, cancel_event):
    command = [sys.executable, "-IB", "-X", "utf8", "-c", _GATE, *cmd]
    proc = None
    workers = []
    try:
        with _job() as attach:
            proc = subprocess.Popen(command, cwd=root, env=environment(root),
                                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                    bufsize=0, creationflags=subprocess.CREATE_NO_WINDOW)
            attach(proc.pid)
            engines._check_active(cancel_event)
            if time.monotonic() >= deadline:
                raise engines.ReviewError(engines._TIMEOUT)
            return _pump(proc, provider, b"!" + body, deadline, cancel_event, workers)
    finally:
        # Also cover failure to attach, before the helper was released.
        if proc is not None:
            if proc.poll() is None:
                proc.kill()
            proc.wait(timeout=3)
            for worker in workers:
                worker.join(timeout=1)
            for stream in (proc.stdin, proc.stdout, proc.stderr):
                stream.close()


def _pump(proc, provider, body, deadline, cancel_event, workers):
    """Windows selectors cannot wait on anonymous pipes. Bound both readers."""
    events = queue.Queue(maxsize=64)
    done = threading.Event()
    capture = engines._Capture(provider)

    def send(item):
        while not done.is_set():
            try:
                events.put(item, timeout=.05)
                return
            except queue.Full:
                pass

    def pipe(stream):
        try:
            if stream is proc.stdin:
                remaining = memoryview(body)
                while remaining:
                    n = stream.write(remaining[:16384])
                    if not n:
                        raise BrokenPipeError
                    remaining = remaining[n:]
                stream.close()
            else:
                while not done.is_set():
                    data = stream.read(32768)
                    if not data:
                        break
                    send((stream, data))
            send((stream, b""))
        except (OSError, ValueError):
            send((stream, None))

    try:
        for handle in (proc.stdin, proc.stdout, proc.stderr):
            worker = threading.Thread(target=pipe, args=(handle,), daemon=True)
            worker.start()
            workers.append(worker)
        active = 3
        while active or proc.poll() is None:
            engines._check_active(cancel_event)
            left = deadline - time.monotonic()
            if left <= 0:
                raise engines.ReviewError(engines._TIMEOUT)
            try:
                stream, data = events.get(timeout=min(left, .05))
            except queue.Empty:
                continue
            if data is None:
                raise engines.ReviewError("审查客户端管道中断，本次已停止。")
            if not data:
                active -= 1
            else:
                capture.accept(data, stream is proc.stderr)
        engines._check_active(cancel_event)
        return capture.finish(proc.returncode)
    finally:
        done.set()
