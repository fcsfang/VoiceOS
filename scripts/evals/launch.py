"""Measure just the child we launch with an empty, disposable library."""
import ctypes
import json
import os
import statistics
import subprocess
import tempfile
import time
from pathlib import Path


class Usage(ctypes.Structure):
    # <sys/resource.h>, RUSAGE_INFO_V0
    _fields_ = [("uuid", ctypes.c_uint8 * 16)] + [(name, ctypes.c_uint64) for name in
        "user system wakeups interrupts pageins wired resident physical start exit".split()]


def measure(app):
    usage = ctypes.CDLL("/usr/lib/libproc.dylib").proc_pid_rusage
    with tempfile.TemporaryDirectory(prefix="voiceos-evaluation-") as tmp:
        root = Path(tmp)
        log = root / "processing-metrics.jsonl"
        trace = root / "launch.tsv"
        env = {k: v for k, v in os.environ.items() if not k.startswith("VOICEOS_")}
        env.update(VOICEOS_DATA_DIR=tmp, VOICEOS_STARTUP_TRACE=str(trace))
        with subprocess.Popen([app], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as child:
            try:
                deadline = time.monotonic() + 90
                samples = []
                idle = []
                ready = None
                while child.poll() is None and time.monotonic() < deadline:
                    now = time.monotonic()
                    rec = Usage()
                    if usage(child.pid, 0, ctypes.byref(rec)) != 0:
                        return dict(ok=False, reason="进程内存不可用")
                    mib = rec.physical / 1048576
                    samples.append(mib)
                    if ready is None and trace.exists() and "start.end" in trace.read_text():
                        ready = now
                    if ready is not None and now >= ready + 5:
                        idle.append((now, mib, rec.user + rec.system))
                        if now >= idle[0][0] + 30:
                            break
                    time.sleep(1 if idle else .10)
                if not log.exists() or len(idle) < 2 or idle[-1][0]-idle[0][0] < 30:
                    return dict(ok=False, reason="启动记录或空闲窗口不完整")
                events = [json.loads(line) for line in log.read_text().splitlines()]
                ms = next(e["ms"] for e in events if e["stage"] == "启动刷新")
                cpu = (idle[-1][2]-idle[0][2]) / 1e7 / (idle[-1][0]-idle[0][0])
                return dict(ok=True, refresh=round(ms, 2), peak=round(max(samples), 2),
                            idle=round(statistics.median(x[1] for x in idle), 2), cpu=round(cpu, 2))
            finally:
                if child.poll() is None:
                    child.terminate()
                    try:
                        child.wait(10)
                    except subprocess.TimeoutExpired:
                        child.kill()
