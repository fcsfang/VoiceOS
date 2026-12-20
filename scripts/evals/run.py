#!/usr/bin/env python3
"""Local VoiceOS evaluation entry point."""
import argparse
import json
import os
from datetime import datetime, timezone
from pathlib import Path

from library import HOME, LIBRARY, audit, freeze


def main():
    os.umask(0o077)
    p = argparse.ArgumentParser()
    p.add_argument("command", choices=["freeze", "audit"])
    p.add_argument("--library", type=Path, default=LIBRARY)
    p.add_argument("--home", type=Path, default=HOME)
    p.add_argument("--held", action="store_true")
    args = p.parse_args()
    args.home.mkdir(parents=True, exist_ok=True)
    manifest = args.home / "cases.json"
    if args.command == "freeze":
        return freeze(args.library, manifest)
    cases = [c for c in json.loads(manifest.read_text()) if (c["split"] == "held") == args.held]
    report = audit(args.library, cases)
    out = args.home / ("audit-" + datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ") + ".json")
    out.write_text(json.dumps(report, ensure_ascii=False, indent=2))
    print(out, report["存量观察"], report["疑点"])
    print({key: sum(row[key] for row in report["案例"]) for key in
           ["音轨", "原件匹配", "有当前稿", "当前版本笔记", "引用", "逐字定位"]})


if __name__ == "__main__":
    main()
