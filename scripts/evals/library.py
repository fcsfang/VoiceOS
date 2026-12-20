"""Read-only local evidence. Never export source text, titles or recording paths."""
import hashlib
import json
import sqlite3
from pathlib import Path

LIBRARY = Path.home() / "Library/Application Support/VoiceOS"
HOME = Path.home() / "Library/Application Support/VoiceOS-Evals"


def digest(data):
    return hashlib.sha256(json.dumps(data, sort_keys=True, ensure_ascii=False).encode()).hexdigest()


def connect(root):
    db = sqlite3.connect((root / "voiceos.sqlite").resolve().as_uri() + "?mode=ro", uri=True)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA query_only=ON")
    db.execute("BEGIN")
    return db


def sources(db):
    return {r["id"]: dict(r) for r in db.execute("""
        SELECT s.id, s.duration, s.origin, s.relative_path, s.expected_hash, s.expected_bytes,
               s.policy_version, json_extract(s.presentation_json,'$.recordingContext') AS pairing, t.current_version_id AS version, v.text, j.state, j.attempts
        FROM sources s LEFT JOIN transcripts t ON t.source_id=s.id
        LEFT JOIN transcript_versions v ON v.id=t.current_version_id
        LEFT JOIN jobs j ON j.id=t.job_id
        WHERE s.kind='audio' AND s.state='saved' ORDER BY s.id
    """)}


def asset(root, row):
    path = (root / row["relative_path"]).resolve()
    if not path.is_relative_to((root / "assets").resolve()):
        raise ValueError("原件不在受管目录")
    return path


def verified(root, row):
    try:
        path = asset(root, row)
        if path.stat().st_size != row["expected_bytes"]:
            return False
        h = hashlib.sha256()
        with path.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                h.update(chunk)
        return h.hexdigest() == row["expected_hash"].lower()
    except (OSError, ValueError, TypeError, AttributeError):
        return False


def groups(db, rows):
    # Keep overlapping legacy merged notes and their successor notes in one split.
    sets = [{i} for i in rows]
    for note in db.execute("SELECT transcript_versions_json FROM material_notes"):
        members = set(json.loads(note[0])) & rows.keys()
        if members:
            sets = merge(sets, members)
    for i, row in rows.items():
        paired = json.loads(row["pairing"] or "{}").get("externalSourceID")
        if paired in rows:
            sets = merge(sets, {i, paired})
    hashes = {}
    for i, r in rows.items():
        hashes.setdefault(r["expected_hash"], set()).add(i)
    for ids in hashes.values():
        if len(ids) > 1:
            sets = merge(sets, ids)
    return sorted((sorted(s) for s in sets), key=digest)


def merge(sets, members):
    union = set(members)
    for s in sets:
        if members & s:
            union.update(s)
    return [s for s in sets if not members & s] + [union]


def fingerprint(ids, rows):
    return digest([{k: v for k, v in rows[i].items() if k not in ("attempts", "state", "relative_path")}
                   for i in ids if i in rows])


def freeze(root, output):
    db = connect(root)
    rows = sources(db)
    bins = {}
    for ids in groups(db, rows):
        duration = max(rows[i]["duration"] or 0 for i in ids)
        label = ("多源" if len(ids) > 1 else rows[ids[0]]["origin"]) + (
            "短" if duration < 120 else "中" if duration < 1800 else "长")
        bins.setdefault(label, []).append(ids)
    cases = []
    while len(cases) < 30 and any(bins.values()):
        for label in sorted(bins):
            if bins[label] and len(cases) < 30:
                ids = bins[label].pop()
                split = ("dev", "regression", "dev", "regression", "held")[len(cases) % 5]
                cases.append(dict(ids=ids, group=label, split=split, fingerprint=fingerprint(ids, rows)))
    if not cases:
        raise ValueError("没有可用录音")
    with output.open("x") as f:
        json.dump(cases, f, ensure_ascii=False, indent=2)
    print(f"已冻结 {len(cases)} 组，{sum(len(c['ids']) for c in cases)} 条音轨")


def observe(db):
    one = lambda query: db.execute(query).fetchone()[0]
    return {
        "库版本": one("PRAGMA user_version"),
        "在库录音": one("SELECT count(*) FROM sources WHERE kind='audio' AND state='saved'"),
        "音频转写任务状态": dict(db.execute("""
            SELECT coalesce(j.state,'unknown'),count(*) FROM sources s
            LEFT JOIN jobs j ON j.source_id=s.id AND j.stage='transcription'
            WHERE s.kind='audio' AND s.state='saved' GROUP BY 1""")),
        "处理意图状态": dict(db.execute("SELECT state,count(*) FROM processing_intents GROUP BY state")),
        "已有笔记表达数": one("SELECT count(DISTINCT expression_key) FROM material_notes"),
        "有结果的行动数": one("SELECT count(DISTINCT action_id) FROM action_feedback WHERE kind='outcome'"),
        "本地提醒链接": dict(db.execute("SELECT state,count(*) FROM reminder_links GROUP BY state")),
        "同一行动多个已链接外部 ID": one("""SELECT count(*) FROM (SELECT action_id FROM reminder_links
            WHERE state='linked' GROUP BY action_id HAVING count(DISTINCT external_id)>1)"""),
    }


def audit(root, cases):
    db = connect(root)
    rows = sources(db)
    result = {"存量观察": observe(db), "案例": [], "疑点": []}
    if db.execute("PRAGMA integrity_check").fetchone()[0] != "ok" or db.execute("PRAGMA foreign_key_check").fetchone():
        result["疑点"].append("数据库完整性或外键异常")
    notes = []
    seen = set()
    for n in db.execute("SELECT * FROM material_notes ORDER BY created_at DESC, id DESC"):
        if n["expression_key"] not in seen:
            seen.add(n["expression_key"])
            notes.append((json.loads(n["transcript_versions_json"]), json.loads(n["note_json"])))
    for c in cases:
        ids = c["ids"]
        tag = c["fingerprint"][:10]
        if c["fingerprint"] != fingerprint(ids, rows):
            result["疑点"].append(tag + " 输入、权限或版本已变，停止配对")
            continue
        observed = [rows[i] for i in ids]
        good = sum(verified(root, r) for r in observed)
        if good < len(ids):
            result["疑点"].append(tag + " 原件待查")
        anchors = []
        current = 0
        for versions, note in notes:
            if not set(versions).issubset(ids) or not versions:
                continue
            if any(rows[i]["version"] != v for i, v in versions.items()):
                continue
            current += 1
            for section in note.get("blocks") or note["sections"]:
                for paragraph in section.get("paragraphs", []):
                    for a in paragraph.get("anchors", []):
                        i = a.get("sourceID")
                        anchors.append(bool(i in versions and a.get("quote")
                                            and a["quote"] in (rows[i]["text"] or "")
                                            and a.get("transcriptVersionID", versions[i]) == versions[i]))
        result["案例"].append(dict(代号=tag, 类别=c["group"], 分组=c["split"], 音轨=len(ids),
                                   原件匹配=good, 有当前稿=sum(bool(r["text"]) for r in observed),
                                   当前版本笔记=current, 引用=len(anchors), 逐字定位=sum(anchors)))
    return result
