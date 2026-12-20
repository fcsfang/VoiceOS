"""Local status and latency evidence. No transcript, source name or service error."""
import json
import math
import statistics
from collections import Counter, defaultdict
from datetime import datetime, timezone


def summary(values):
    if not values:
        return "未知"
    result = f"n={len(values)}，中位 {statistics.median(values):.2f}，最慢 {max(values):.2f}"
    if len(values) >= 20:
        result += f"，P95 {sorted(values)[math.ceil(len(values)*.95)-1]:.2f}"
    return result


def timing(root):
    totals, first, retries = [], [], 0
    counts = Counter()
    errors = 0
    phases = defaultdict(dict)

    def events(path):
        nonlocal errors
        try:
            with path.open("rb") as f:
                for line in f:
                    try:
                        row = json.loads(line)
                        if isinstance(row, dict):
                            yield row
                        else:
                            errors += 1
                    except (UnicodeError, ValueError):
                        errors += 1
        except OSError:
            errors += 1

    for path in (root / "整理").rglob("*.timing.jsonl"):
        if path.is_symlink() or not path.resolve().is_relative_to(root.resolve()):
            continue
        for row in events(path):
            kind = row.get("outcome")
            if kind not in ("completed", "connection_failure", "cache_hit", "error"):
                kind = "other"
            counts[kind] += 1
            if kind == "cache_hit":
                continue
            if row.get("attempt", 1) > 1:
                retries += 1
            if kind == "completed":
                for key, values in [("elapsed_s", totals), ("first_output_s", first)]:
                    v = row.get(key)
                    if isinstance(v, (float, int)) and math.isfinite(v) and v >= 0:
                        values.append(v)
    result = {"整理请求记录（留存文件）": dict(counts) or "无记录", "其中重试尝试": retries if counts else "未知",
              "已完成调用总耗时（秒）": summary(totals), "已完成调用首输出（秒）": summary(first)}
    # Pair starts and ends by random operation ID. One multi-track operation is one observation.
    for name in ["processing-metrics.previous.jsonl", "processing-metrics.jsonl"]:
        path = root / name
        if not path.is_file() or path.is_symlink():
            continue
        for row in events(path):
            stage = row.get("stage")
            if stage not in ("启动刷新", "转写", "校正", "理解", "笔记") or not isinstance(row.get("id"), str):
                errors += 1
                continue
            phases[stage][row["id"]] = row
    for stage, records in phases.items():
        days = defaultdict(list)
        for row in records.values():
            day = datetime.fromtimestamp(row["at"], timezone.utc).date().isoformat()
            days[(day, row["build"])].append(row)
        for (day, build), records in sorted(days.items()):
            states = Counter(r["status"] for r in records)
            elapsed = [r["ms"] for r in records if r["status"] == "completed" and "ms" in r]
            result[f"{day} UTC · {build} · {stage}"] = f"{dict(states)}，完成耗时 ms {summary(elapsed)}"
    if not phases:
        result["阶段日志"] = "暂无数据，需运行含观测的应用版本"
    if errors:
        result["日志不可读项"] = errors
    return result
