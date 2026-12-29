"""Local, per-review model preferences. No provider queries on the review path."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path.home() / ".local/share/orca-duo"
if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))
SETTINGS = ROOT / "model-settings.json"
CATALOG = ROOT / "model-catalog.json"
PROVIDERS = {"codex": "Codex", "agy": "反重力"}
# Long-running autonomous modes do not belong in one-shot text-only reviews.
LEVELS = ("none", "low", "medium", "high", "xhigh", "max", "ultra")
ID = re.compile(r"[a-zA-Z0-9][a-zA-Z0-9._-]{0,79}")
NAME = re.compile(r"[\w .()+/-]{1,60}")
INVALID = "双审模型设置无效，请在「模型设置」重新选择并保存。"


class SettingsError(ValueError):
    pass


def _read(path, limit):
    with path.open("rb") as fh:
        data = fh.read(limit+1)
    if len(data) > limit:
        raise SettingsError(INVALID)
    obj = json.loads(data)
    if not isinstance(obj, dict) or type(obj.get("version")) is not int or obj["version"] != 1:
        raise SettingsError(INVALID)
    return obj


def _write(path, obj):
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".dual-model-", delete=False) as fh:
        try:
            fh.write(json.dumps(obj, ensure_ascii=False, indent=2).encode("utf-8") + b"\n")
            fh.flush()
            os.fsync(fh.fileno())
            os.replace(fh.name, path)
        finally:
            if os.path.exists(fh.name):
                os.unlink(fh.name)


def _valid(model, label):
    return (isinstance(model, str) and ID.fullmatch(model)
            and isinstance(label, str) and NAME.fullmatch(label) and label.strip())


def codex_rows(data):
    """Retain only public selectable identifiers and supported effort levels."""
    out = {}
    for item in json.loads(data)["models"]:
        slug, label = item.get("slug"), item.get("display_name")
        if item.get("visibility") != "list" or not _valid(slug, label):
            continue
        levels = {r["effort"] for r in item.get("supported_reasoning_levels", [])}
        row = dict(id=slug, label=label, efforts=[""]+[e for e in LEVELS if e in levels])
        # Old catalogs don't specify tiers. Only disable Fast on explicit evidence.
        tiers = item.get("service_tiers")
        speeds = item.get("additional_speed_tiers")
        if isinstance(tiers, list) or isinstance(speeds, list):
            row["supportsFast"] = "fast" in (speeds or []) or any(
                isinstance(t, dict) and t.get("id") in ("priority", "fast") for t in tiers or [])
        out[slug] = row
    return list(out.values())


def agy_rows(data):
    """An agy variant is a single slug, even though the UI has two controls."""
    out = {}
    for line in data.splitlines():
        slug, _, label = line.partition("\t")
        if not _valid(slug, label):
            continue
        stem, sep, suffix = slug.rpartition("-")
        if sep and suffix in LEVELS:
            if not label.lower().endswith(" (" + suffix + ")"):
                continue
            label = label[:-(len(suffix)+3)]
            if not _valid(stem, label):
                continue
            entry = out.setdefault(stem, dict(id=stem, label=label, efforts=[]))
            if suffix not in entry["efforts"]:
                entry["efforts"].append(suffix)
        else:
            out[slug] = dict(id=slug, label=label, efforts=[""])
    order = ("",)+LEVELS
    for row in out.values():
        row["efforts"].sort(key=order.index)
    return list(out.values())


def _args(provider, model, effort):
    if provider not in PROVIDERS or not isinstance(model, str) or not isinstance(effort, str):
        raise SettingsError(INVALID)
    if model == "" and effort == "":
        return []
    if not ID.fullmatch(model) or effort not in ("",)+LEVELS:
        raise SettingsError(INVALID)
    if provider == "agy":
        return ["--model", model + ("-"+effort if effort else "")]
    return ["--model", model]+(["--effort", effort] if effort else [])


def _speed_args(provider, fast):
    if provider != "codex" or type(fast) is not bool:
        raise SettingsError(INVALID)
    return ["--service-tier", "fast"] if fast else []


def cli_args(provider, frozen):
    # Never pass arbitrary saved flags, and never re-read mutable preferences mid-review.
    if not isinstance(frozen, dict):
        raise SettingsError(INVALID)
    args = _args(provider, frozen.get("model"), frozen.get("effort"))
    # Settings without the key default to Fast. Previously pinned reviews
    # without it must keep exactly the command they started with.
    if "fast" in frozen:
        args += _speed_args(provider, frozen["fast"])
    if frozen.get("args") != args:
        raise SettingsError(INVALID)
    return args


def resolved(providers, settings):
    result, catalog = {}, None
    for provider in providers:
        choice = settings.get(provider)
        if not isinstance(choice, dict):
            raise SettingsError(INVALID)
        model, effort = choice.get("model"), choice.get("effort")
        args = _args(provider, model, effort)
        label = "CLI 默认"
        row = None
        if model:
            if catalog is None:
                catalog = _read(CATALOG, 131072)
            row = next((r for r in catalog[provider] if r["id"] == model), None)
            if (not row or not _valid(model, row["label"]) or
                    not isinstance(row["efforts"], list) or effort not in row["efforts"]):
                raise SettingsError(PROVIDERS[provider]+" 的模型或强度已不可用，请在「模型设置」重新选择。")
            label = row["label"]
        entry = dict(model=model, effort=effort, label=label)
        if provider == "codex":
            fast = choice.get("fast", True)
            args += _speed_args(provider, fast)
            if fast and row and row.get("supportsFast") is False:
                raise SettingsError("此 Codex 模型不支持 Fast，请在双审模型设置中选择普通速度或更换模型。")
            entry["fast"] = fast
        elif "fast" in choice:
            raise SettingsError(INVALID)
        entry["args"] = args
        result[provider] = entry
    return result


def defaults():
    return dict(version=1, codex=dict(model="", effort="", fast=True), agy=dict(model="", effort=""))


def freeze(providers):
    try:
        try:
            prefs = _read(SETTINGS, 4096)
        except FileNotFoundError:
            prefs = defaults()
        return resolved(providers, prefs)
    except SettingsError:
        raise
    except (OSError, ValueError, TypeError, KeyError, AttributeError, RecursionError):
        raise SettingsError(INVALID) from None


def save(settings):
    if not isinstance(settings, dict) or settings.get("version") != 1:
        raise SettingsError(INVALID)
    selected = resolved(PROVIDERS, settings)
    saved = defaults()
    for p, entry in selected.items():
        saved[p] = {k:entry[k] for k in ("model", "effort", "fast") if k in entry}
    _write(SETTINGS, saved)


def fetch(provider):
    # Invoked only by the explicit refresh button. No prompts or chat content.
    from engines import _find_cli, _env, ReviewError
    try:
        exe = str(_find_cli(provider))
    except ReviewError:
        raise ValueError() from None
    cmd = ([exe, "--no-daemon", "debug", "models"] if provider == "codex"
           else [exe, "models"])
    with tempfile.TemporaryDirectory(prefix="orca-model-list-", dir="/tmp") as folder:
        buf = subprocess.check_output(cmd, cwd=folder, stdin=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL, timeout=12, env=_env())
    rows = (codex_rows if provider == "codex" else agy_rows)(buf.decode("utf-8"))
    if not rows or len(rows)>150:
        raise ValueError()
    return rows


def refresh():
    try:
        output = _read(CATALOG, 131072)
    except (ValueError, OSError, RecursionError):
        output = {"version": 1}
    failed = []
    with ThreadPoolExecutor(max_workers=2) as pool:
        jobs = {p:pool.submit(fetch, p) for p in PROVIDERS}
        for p, job in jobs.items():
            try:
                output[p] = job.result()
            except (OSError, ValueError, TypeError, KeyError, AttributeError, subprocess.SubprocessError):
                failed.append(PROVIDERS[p])
                output.setdefault(p, [])
    if len(failed) < len(PROVIDERS):
        _write(CATALOG, output)
    return failed


def main():
    os.umask(0o077)
    try:
        if sys.argv[1:] == ["refresh"]:
            print(json.dumps({"failed":refresh()}))
        elif sys.argv[1:] == ["save"]:
            data = sys.stdin.buffer.read(4097)
            if len(data)>4096:
                raise SettingsError(INVALID)
            save(json.loads(data))
            print('{"failed":[]}')
        else:
            return 2
    except (ValueError, OSError, KeyError, TypeError, AttributeError, RecursionError):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
