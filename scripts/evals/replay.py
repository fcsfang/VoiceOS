"""Replay using the actual Swift store and model ports, with no daily-store writes."""
import json
import re
import subprocess
import tempfile
import time
import unicodedata
import wave
from pathlib import Path

from library import asset, connect, digest, fingerprint, silent, sources, verified

ROOT = Path(__file__).resolve().parents[2]
CHECK = ROOT / ".build/debug/voiceos-check"
SCRIPT = "天文台的望远镜需要检修。先检查镜片，再调整支架。下周一提交观测报告。"
# Fixed lexical probes. These are deliberately not general semantic judgements.
PROBES = [
    (["蓝杉.*报告|报告.*蓝杉"], ["星桥", "预算", "蓝杉", "陶艺"]),
    ([], ["松木", "隔音", "扩建"]),
    (["海图", "样品"], ["海图", "船厂", "样品"]),
]


def normalize(s):
    return "".join(c for c in unicodedata.normalize("NFKC", s).casefold()
                   if not c.isspace() and not unicodedata.category(c).startswith("P"))


def distance(a, b):
    costs = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        row = [i]
        for j, y in enumerate(b, 1):
            row.append(min(costs[j] + 1, row[-1] + 1, costs[j-1] + (x != y)))
        costs = row
    return costs[-1]


def check(*args):
    r = subprocess.run([CHECK, *args], cwd=ROOT, capture_output=True, timeout=None if args[0] == "transcribe-qwen" else 1800, check=True)
    return json.loads(r.stdout)


def speech(root, path, duration, reference=None):
    cfg = json.loads((root / "LocalSpeech/qwen-local-config.json").read_text())
    with tempfile.TemporaryDirectory(prefix="voiceos-asr-") as tmp:
        store = Path(tmp)
        started = time.monotonic()
        imported = check("import-personal-audio", store, path, "eval-import")
        start = time.monotonic()
        end = check("transcribe-qwen", store, cfg["python"], ROOT / "scripts/asr/qwen-local.py", cfg["model"])
        elapsed = time.monotonic() - start
        row = next(iter(sources(connect(store)).values()))
        if not (imported["integrity"] and end["integrity"] and len(end["records"]) == 1
                and verified(store, row) and row["state"] == "completed" and row["text"]):
            return {"ok": False, "reason": "转写或原件核验未完成"}
        data = dict(ok=True, seconds=round(time.monotonic() - started, 3),
                    rtf=round(elapsed / duration, 4), duration=round(duration, 3),
                    backend=Path(cfg["model"]).name)
        if reference:
            expected = normalize(reference)
            data.update(errors=distance(expected, normalize(row["text"])), chars=len(expected))
        return data


def synthetic(root, home):
    audio = home / "speech-v1.wav"
    if not audio.exists():
        with tempfile.TemporaryDirectory(dir=home) as tmp:
            temp = Path(tmp) / audio.name
            subprocess.run(["say", "-v", "Tingting", "--file-format=WAVE", "--data-format=LEI16@22050",
                            "-o", temp, SCRIPT], check=True, capture_output=True)
            temp.replace(audio)
    with wave.open(str(audio)) as f:
        result = speech(root, audio, f.getnframes() / f.getframerate(), SCRIPT)
    result["input"] = digest(audio.read_bytes().hex())
    return result


def real(root, case, index):
    rows = sources(connect(root))
    if fingerprint(case["ids"], rows) != case["fingerprint"]:
        return dict(ok=False, reason="样本已变")
    row = rows[case["ids"][index]]
    if not verified(root, row):
        return dict(ok=False, reason="原件待查")
    if not row["text"] and silent(root, row):
        return dict(ok=True, silent=True)
    return speech(root, asset(root, row), row["duration"])


def search():
    r = check("eval")
    return dict(ok=r["integrity"] and r["empty"] and r["updated"] and r["hits"] == 2, **r)


def writing(root, i):
    r = check("eval", str(i), root)
    tasks = r.get("tasks", [])
    patterns, words = PROBES[i]
    remaining = tasks.copy()
    for pattern in patterns:
        hit = next((s for s in remaining if re.search(pattern, s)), None)
        if hit:
            remaining.remove(hit)
    return dict(ok=r.get("state") == "completed" and bool(r.get("note")),
                state=r.get("state", "error"), note=bool(r.get("note")), model=r["model"],
                prompts=r["prompts"], review=r.get("review"), provider=r["provider"], effort=r["effort"],
                example={"note": r.get("note"), "tasks": tasks},
                matched=len(tasks)-len(remaining), expected=len(patterns),
                predicted=len(tasks), feedback=r.get("feedback"),
                anchors=sum(w in r.get("note", "") for w in words), words=len(words))


def attempt(fn, *args):
    try:
        return fn(*args)
    except (OSError, ValueError, KeyError, StopIteration, subprocess.SubprocessError, wave.Error, EOFError, ZeroDivisionError) as exc:
        # Captured stderr can contain personal paths, service messages or source text.
        return dict(ok=False, reason=type(exc).__name__, code=getattr(exc, "returncode", None))


def run(root, home, cases, cloud, full):
    results = {"检索": attempt(search), "标准语音": attempt(synthetic, root, home)}
    selected = cases if full else sorted(cases, key=lambda c: (len(c["ids"]) != 1, "短" not in c["group"], c["group"] != "user短"))[:1]
    for c in selected:
        for i in range(len(c["ids"])):
            key = c["fingerprint"][:10] + "-" + str(i + 1)
            results[key] = attempt(real, root, c, i)
    if cloud:
        for i in range(len(PROBES)):
            results["表达" + str(i + 1)] = attempt(writing, root, i)
    return results
