#!/usr/bin/env python3
"""Run from a checkout. All private inputs and outputs stay outside git by default."""
import argparse
import json
import os
import platform
import subprocess
from datetime import datetime, timezone
from pathlib import Path

import replay
import launch
from observation import timing
from library import HOME, LIBRARY, audit, connect, digest, freeze, observe
from report import metrics, render


def git(*args):
    return subprocess.check_output(["git", *args], cwd=replay.ROOT, text=True).strip()


def main():
    os.umask(0o077)
    p = argparse.ArgumentParser()
    p.add_argument("command", choices=["freeze", "audit", "run", "observe"])
    p.add_argument("--library", type=Path, default=LIBRARY)
    p.add_argument("--home", type=Path, default=HOME)
    p.add_argument("--held", action="store_true")
    p.add_argument("--app", action="store_true", help="启动独立空库 Debug 应用测内存与 CPU")
    p.add_argument("--full", action="store_true", help="重放所选集合每一条完整音轨")
    p.add_argument("--cloud", action="store_true", help="仅向已配置服务发送三条内置虚构材料及其结果")
    p.add_argument("--repeat", type=int, default=1)
    p.add_argument("--baseline", type=Path, help="明确指定对照报告，否则仅按相同范围寻找最近一次重放")
    p.add_argument("--standalone", action="store_true", help="只测本次，不找对照")
    args = p.parse_args()
    if args.repeat < 1 or (args.command != "run" and (args.app or args.baseline or args.cloud or args.full or args.repeat != 1)):
        p.error("比较、重复与重放选项仅用于 run，轮数至少为 1")
    args.home.mkdir(parents=True, exist_ok=True)
    manifest = args.home / "cases.json"
    if args.command == "freeze":
        return freeze(args.library, manifest)
    if args.standalone and args.baseline:
        p.error("不能同时使用 --standalone 和 --baseline")
    base = json.loads(args.baseline.read_text()) if args.baseline else None
    if base is not None and (base.get("mode") != "run" or not base.get("scores") or not base.get("scope")):
        p.error("基线必须是 run 生成的 JSON 报告")
    stamp = datetime.now(timezone.utc)
    revision = git("rev-parse", "--short", "HEAD") + ("+dirty" if git("status", "--porcelain") else "")
    report = {"at": stamp.isoformat(), "revision": revision, "mode": args.command, "trials": [], "疑点": []}
    if args.command == "observe":
        report["存量观察"] = observe(connect(args.library))
    else:
        cases = [c for c in json.loads(manifest.read_text()) if (c["split"] == "held") == args.held]
        if not cases:
            p.error("所选集合为空")
        report.update(audit(args.library, cases))
        if args.command == "run":
            products = [] if args.app else ["--product", "voiceos-check"]
            subprocess.run(["swift", "build", *products, "-j", "4"], cwd=replay.ROOT, check=True)
            runs = report["trials"]
            for _ in range(args.repeat):
                runs.append(replay.run(args.library, args.home, cases, args.cloud, args.full))
                if args.app:
                    runs[-1]["空库启动"] = replay.attempt(launch.measure, replay.CHECK.with_name("VoiceOS"))
            report["scores"] = metrics(runs)
            report["scope"] = dict(protocol=1, cases=digest(cases), system=platform.platform(),
                                   machine=subprocess.check_output(["sysctl", "-n", "hw.model"], text=True).strip(),
                                   plan=[args.full, args.cloud, args.repeat], inputs=list(runs[0]),
                                   judge=digest([Path(replay.__file__).read_text(), Path(launch.__file__).read_text(),
                                                 (replay.ROOT / "Sources/VoiceOSCheck/Evaluation.swift").read_text(),
                                                 (Path(__file__).parent / "report.py").read_text().split("def assess")[0]]),
                                   wav=runs[0]["标准语音"].get("input"))
            report["models"] = [dict((k, r[k]) for k in ("model", "effort", "prompts", "provider", "backend") if k in r)
                                for r in runs[0].values()]
            if not args.standalone and not base:
                for path in sorted(args.home.glob("run-*.json"), reverse=True):
                    try:
                        previous = json.loads(path.read_text())
                    except (OSError, ValueError):
                        continue
                    if (isinstance(previous, dict) and previous.get("scope") == report["scope"]
                            and previous.get("scores") and not previous.get("疑点")):
                        base = previous
                        break
    report["存量观察"].update(timing(args.library))
    markdown, issues = render(report, base)
    if base:
        report["baseline"] = base["at"]
    report["findings"] = issues
    out = args.home / (args.command+"-"+stamp.strftime("%Y%m%dT%H%M%S%fZ"))
    out.with_suffix(".json").write_text(json.dumps(report, ensure_ascii=False, indent=2))
    out.with_suffix(".md").write_text(markdown)
    print(out.with_suffix(".md"))
    if issues:
        print(*issues, sep="\n")
        raise SystemExit(2)


if __name__ == "__main__":
    main()
