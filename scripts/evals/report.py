"""Aggregate only like evidence. Never silently promote missing measurements to a pass."""
import math
import statistics


def rate(a, n):
    if not n:
        return "未知"
    z = 1.96
    p = a / n
    m = (p + z*z/(2*n))/(1+z*z/n)
    w = z*math.sqrt(p*(1-p)/n + z*z/(4*n*n))/(1+z*z/n)
    return f"{a}/{n} ({p:.1%}，区间 {max(m-w,0):.0%}–{min(m+w,1):.0%})"


def metrics(runs):
    groups = {}
    for trial in runs:
        for name, r in trial.items():
            groups.setdefault(name, []).append(r)
    tasks = [r for k, items in groups.items() if k.startswith("表达") for r in items]
    audio = [r for k, items in groups.items() if "-" in k for r in items if not r.get("silent")]
    synth = groups["标准语音"]
    scores = {}
    for name, rows in groups.items():
        if any(r.get("silent") for r in rows):
            continue
        scores[name+" 执行成功率"] = [sum(x["ok"] for x in rows)/len(runs), "↑"]
    for name, rows in [("合成", synth), ("实录", audio)]:
        if rows and all(r["ok"] for r in rows):
            scores[name+" 转写 RTF 中位数"] = [statistics.median(r["rtf"] for r in rows), "↓"]
    if all(r["ok"] for r in synth):
        scores["合成 CER"] = [sum(r["errors"] for r in synth)/sum(r["chars"] for r in synth), "↓"]
    if tasks and all("matched" in r and r.get("state") == "completed" for r in tasks):
        tp, predicted, expected = [sum(r[k] for r in tasks) for k in ("matched", "predicted", "expected")]
        if predicted:
            scores["任务词项精确率"] = [tp/predicted, "↑"]
        scores["任务词项召回率"] = [tp/expected, "↑"]
        scores["任务词项 F1"] = [2*tp/(predicted+expected), "↑"]
        scores["本地结果回流"] = [sum(r.get("feedback") is True for r in groups["表达1"])/len(runs), "↑"]
    if tasks and all(r.get("note") for r in tasks):
        scores["笔记词项覆盖"] = [sum(r["anchors"] for r in tasks)/sum(r["words"] for r in tasks), "↑"]
    launches = groups.get("空库启动", [])
    if launches and all(row["ok"] for row in launches):
        for key, label in [("refresh", "启动刷新 ms"), ("peak", "启动窗口峰值 MiB"),
                           ("idle", "空闲中位 MiB"), ("cpu", "空闲 CPU %")]:
            scores[label] = [statistics.median(row[key] for row in launches), "↓"]
    return scores


def assess(report, base=None):
    issues = report["疑点"].copy()
    runs = report["trials"]
    scores = report.get("scores", {})
    if any(not v["ok"] for run in runs for v in run.values()):
        issues.append("重放有失败或未知，不能只统计成功样本")
    if any(v.get("feedback") is not True for run in runs for k, v in run.items() if k == "表达1"):
        issues.append("首例单任务的本机结果回流未证实")
    if any(not v.get("review") for run in runs for k, v in run.items() if k.startswith("表达")):
        issues.append("模型复核缺项")
    for run in runs:
        for key, value in run.items():
            if not key.startswith("表达") or not value["ok"]:
                continue
            if value["matched"] != value["expected"] or value["matched"] != value["predicted"]:
                issues.append(key+" 待办词项有错漏")
            if value["anchors"] != value["words"]:
                issues.append(key+" 笔记词项有遗漏，需核对改写")
            review = value.get("review") or {}
            if any(review.get(k) is False for k in ("attributed", "faithful", "complete")):
                issues.append(key+" 复核提示语义风险，尚未确认")
    for row in report.get("案例", []):
        if row["引用"] != row["逐字定位"]:
            issues.append(row["代号"]+" 有引用不能定位")
        if row["音轨"] - row["有当前稿"] > row.get("全静音缺稿", 0):
            issues.append(row["代号"]+" 缺稿原因待查")
    if report["存量观察"].get("同一行动多个已链接外部 ID"):
        issues.append("同一行动存在多个外部链接，需核对")
    if base and (report["scope"] != base["scope"] or report["疑点"] or base.get("疑点")):
        issues.append("比较条件不同，拒绝计算差值")
        base = None
    changes = {}
    if base:
        for k, (value, direction) in base["scores"].items():
            if k not in scores:
                issues.append(k+" 缺测")
                continue
            delta = scores[k][0] - value
            changes[k] = delta
            if (direction == "↑" and delta < 0) or (direction == "↓" and delta > (0 if "CER" in k else value*.10)):
                issues.append(k+" 变化超过阈值，需复测")
    return list(dict.fromkeys(issues)), changes


def render(report, base=None):
    runs = report["trials"]
    issues, changes = assess(report, base)
    lines = ["# VoiceOS 评估 v1.0", "", f'{report["at"]} · {report["revision"]} · {report["mode"]}',
             "", "**" + ("需排查" if issues else "已测范围未见阻断，完整发布条件仍未验证") + "**", ""]
    lines += ["- "+i for i in issues]
    if base:
        lines += ["", "对照记录 "+base["at"]+" · "+base["revision"]]
    if runs:
        identities = list(dict.fromkeys(m.get("model", m.get("backend")) for m in report["models"] if m))
        lines += ["", "模型　"+" / ".join(identities)]
        cases = [k for k in runs[0] if not any(r[k].get("silent") for r in runs)]
        counts = [sum(run[k]["ok"] for run in runs) for k in cases]
        lines += ["", "## 隔离重放", "",
                  f"共 {len(cases)} 个不同任务，每项 {len(runs)} 轮。以下比例仅指技术执行，混合任务不代表产品成功率。",
                  "", "首次成功 "+rate(sum(r["ok"] for r in runs[0].values()), len(cases)),
                  "", "至少一次 "+rate(sum(n>0 for n in counts), len(cases)),
                  "", "每轮成功 "+rate(sum(n==len(runs) for n in counts), len(cases)),
                  "", "|指标|方向|本次|差值|", "|---|---|---:|---:|"]
        for k, (v, direction) in report["scores"].items():
            diff = f"{changes[k]:+.4f}" if k in changes else "—"
            lines.append(f"|{k}|{direction}|{v:.4f}|{diff}|")
        lines += ["", "比例按 0–1 展示。RTF 包含子进程和模型加载。实录没有独立逐字稿，不能计算真实 CER。", "",
                  "### 逐例证据", ""]
        for i, run in enumerate(runs, 1):
            for k, r in run.items():
                prefix = f"- 第 {i} 轮 · {k}　"
                if not r["ok"]:
                    lines.append(prefix+"未完成，"+r.get("reason", r.get("state", "未知")))
                elif r.get("silent"):
                    lines.append(prefix+"全静音，已核对输入，不计入转写重放")
                elif "rtf" in r:
                    lines.append(prefix+f'音频 {r["duration"]} s，导入至转写命令结束 {r["seconds"]} s，RTF {r["rtf"]}'+
                                 (f'，编辑距离 {r["errors"]} / {r["chars"]} 字' if "chars" in r else ""))
                elif "refresh" in r:
                    lines.append(prefix+f'启动到首次刷新 {r["refresh"]} ms，峰值 {r["peak"]} MiB，空闲 {r["idle"]} MiB，CPU {r["cpu"]}%')
                elif "hits" in r:
                    lines.append(prefix+f'前两项命中 {r["hits"]}/2，无匹配查询返回空集，更正后旧词退出且新词命中')
                else:
                    lines.append(prefix+f'待办匹配 {r["matched"]}，预期 {r["expected"]}，实际 {r["predicted"]}，笔记词项 {r["anchors"]}/{r["words"]}')
                    if r.get("review"):
                        failed = [v for key, v in zip(["faithful","complete","attributed","readable","insight"],
                                  ["忠实","完整","归属","可读","启发"]) if not r["review"][key]]
                        lines.append("  - 同模型复核"+("存疑项为 "+"、".join(failed) if failed else "未标出疑点"))
        lines += ["", "词项只验证字面命中。同模型复核未经人工校准，不能代替独立盲评。检索限本机固定查询，回流限本地数据。"]
    if "案例" in report:
        rows = report["案例"]
        total = lambda key: sum(r[key] for r in rows)
        lines += ["", "## 冻结样本的存量核对", "", f'核对 {len(rows)} 组，原件 {total("原件匹配")}/{total("音轨")} 匹配，'
                  f'{total("有当前稿")} 条有当前稿，{total("当前版本笔记")} 篇版本对应的笔记，'
                  f'可定位引用 {total("逐字定位")}/{total("引用")}。无引用时未知。', "",
                  "逐字定位不证明语义正确。缺稿和引用不匹配的组如下。"]
        for r in rows:
            missing = r["音轨"] - r["有当前稿"]
            unlocated = r["引用"] - r["逐字定位"]
            if missing or unlocated:
                lines.append(f'- {r["代号"]}　缺稿 {missing}，已证实全静音 {r.get("全静音缺稿", 0)}，未定位引用 {unlocated}')
    lines += ["", "## 日常库观察", "", "历史状态不参与候选打分。"]
    lines.extend(f"- {key}　{value}" for key, value in report["存量观察"].items())
    lines += ["", "## 未证实", "", "自然语音准确率、语义完整性、外部提醒送达、长期记忆更新、个人满意度及完整端到端成功率。"]
    return "\n".join(lines)+"\n", issues
