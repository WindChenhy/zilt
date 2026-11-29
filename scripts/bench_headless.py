#!/usr/bin/env python3
"""v0.6.4 IPC/启动基准（headless 层）——跨平台驱动（Windows / Linux 同一份）。

测量三件事（全部走 ZILT_HEADLESS=1 的真实分发链路，与前端 invoke 同一
builtin → commands dispatch，不含 GUI 窗口）：
  1. 启动时间：进程拉起 → GET /zilt/health 首次 200（轮询 50ms）
  2. 分发吞吐：POST /zilt/ipc {"method":"greet",...} × N 顺序往返（ops/s + 分位延迟）
  3. 峰值内存：进程 RSS / 峰值工作集（Linux /proc VmRSS+VmHWM；Windows GetProcessMemoryInfo）

输出 JSON（--out）：bench-gate.mjs 消费 perf/gate.json 出回归门禁。
用法：python3 scripts/bench_headless.py --exe zig-out/bin/zilt-app --out .zilt-probe/bench-headless.json
"""
import argparse
import ctypes
import json
import os
import platform
import statistics
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

WINDOWS = platform.system() == "Windows"


class _PROCESS_MEMORY_COUNTERS(ctypes.Structure):
    _fields_ = [
        ("cb", ctypes.c_uint32),
        ("PageFaultCount", ctypes.c_uint32),
        ("PeakWorkingSetSize", ctypes.c_size_t),
        ("WorkingSetSize", ctypes.c_size_t),
        ("QuotaPeakPagedPoolUsage", ctypes.c_size_t),
        ("QuotaPagedPoolUsage", ctypes.c_size_t),
        ("QuotaPeakNonPagedPoolUsage", ctypes.c_size_t),
        ("QuotaNonPagedPoolUsage", ctypes.c_size_t),
        ("PagefileUsage", ctypes.c_size_t),
        ("PeakPagefileUsage", ctypes.c_size_t),
    ]


def rss_windows(pid):
    """Windows：GetProcessMemoryInfo（psapi 动态绑定，无第三方依赖）。"""
    PROCESS_MEMORY_COUNTERS = 0x8
    psapi = ctypes.WinDLL("psapi")
    kernel32 = ctypes.WinDLL("kernel32")
    PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
    h = kernel32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, pid)
    if not h:
        return None, None
    try:
        pmc = _PROCESS_MEMORY_COUNTERS()
        pmc.cb = ctypes.sizeof(pmc)
        if not psapi.GetProcessMemoryInfo(h, ctypes.byref(pmc), pmc.cb):
            return None, None
        return pmc.WorkingSetSize, pmc.PeakWorkingSetSize
    finally:
        kernel32.CloseHandle(h)


def rss_linux(pid):
    """Linux：/proc/<pid>/status 的 VmRSS（当前）+ VmHWM（峰值）。"""
    try:
        with open(f"/proc/{pid}/status", "r") as f:
            cur = peak = None
            for line in f:
                if line.startswith("VmRSS:"):
                    cur = int(line.split()[1]) * 1024
                elif line.startswith("VmHWM:"):
                    peak = int(line.split()[1]) * 1024
            return cur, peak
    except OSError:
        return None, None


def http_get(url, timeout=2.0):
    try:
        with urllib.request.urlopen(url, timeout=timeout) as r:
            return r.status
    except (urllib.error.URLError, urllib.error.HTTPError, OSError):
        return None


def http_post_json(url, payload, timeout=10.0):
    data = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(url, data=data, headers={"Content-Type": "application/json"}, method="POST")
    with urllib.request.urlopen(req, timeout=timeout) as r:
        body = r.read()
    return json.loads(body.decode("utf-8"))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", required=True, help="应用 exe 路径（headless 模式）")
    ap.add_argument("--out", required=True, help="结果 JSON 路径")
    ap.add_argument("--requests", type=int, default=300, help="顺序 dispatch 往返次数")
    ap.add_argument("--startup-timeout", type=float, default=30.0, help="health 就绪超时（秒）")
    args = ap.parse_args()

    port = os.environ.get("ZILT_HEADLESS_PORT", "8790")
    base = f"http://127.0.0.1:{port}"

    env = dict(os.environ)
    env["ZILT_HEADLESS"] = "1"
    env.pop("ZILT_SMOKE_EXIT", None)
    env.pop("ZILT_LINUX_SMOKE", None)

    log = tempfile.NamedTemporaryFile(prefix="zilt-bench-", suffix=".log", delete=False)
    log.close()
    # exe 先转绝对路径：Popen 的 cwd 会切到 exe 所在目录，相对路径在 Linux 上按
    # 新 cwd 解析 → ENOENT（CI 46251775831 实测；Windows CreateProcess 语义不同
    # 才侥幸通过）。cwd 与 exe 统一用绝对值。
    exe_abs = os.path.abspath(args.exe)
    proc = subprocess.Popen(
        [exe_abs],
        env=env,
        stdout=open(log.name, "wb"),
        stderr=subprocess.STDOUT,
        cwd=os.path.dirname(exe_abs) or None,
    )

    result = {"headless": {"exe": args.exe, "port": port}}
    try:
        # 1. 启动时间：spawn → health 首次 200
        t0 = time.perf_counter()
        deadline = t0 + args.startup_timeout
        healthy = False
        while time.perf_counter() < deadline:
            if proc.poll() is not None:
                raise RuntimeError(f"app exited early rc={proc.returncode}; log={log.name}")
            if http_get(f"{base}/zilt/health", timeout=1.0) == 200:
                healthy = True
                break
            time.sleep(0.05)
        startup_ms = (time.perf_counter() - t0) * 1000.0
        if not healthy:
            raise RuntimeError(f"health not ready within {args.startup_timeout}s; log={log.name}")
        result["headless"]["startup_ms"] = round(startup_ms, 1)

        # 2. 分发吞吐：顺序 greet 往返（JSON 解析 + dispatch + 分配，真实链路）
        samples = []
        ok = 0
        t0 = time.perf_counter()
        for _ in range(args.requests):
            ts = time.perf_counter()
            try:
                r = http_post_json(f"{base}/zilt/ipc", {"method": "greet", "args": {"name": "bench"}})
                if r.get("message") == "Hello, bench!":
                    ok += 1
            except Exception:
                pass
            samples.append((time.perf_counter() - ts) * 1000.0)
        total_ms = (time.perf_counter() - t0) * 1000.0
        samples.sort()
        result["headless"]["requests"] = args.requests
        result["headless"]["ok"] = ok
        result["headless"]["ipc_ops_per_s"] = round(args.requests / (total_ms / 1000.0), 1)
        result["headless"]["ipc_avg_ms"] = round(statistics.fmean(samples), 3)
        result["headless"]["ipc_p50_ms"] = round(samples[len(samples) // 2], 3)
        result["headless"]["ipc_p95_ms"] = round(samples[int(len(samples) * 0.95)], 3)

        # 3. 内存
        time.sleep(0.3)
        if WINDOWS:
            cur, peak = rss_windows(proc.pid)
        else:
            cur, peak = rss_linux(proc.pid)
        if peak is not None:
            result["headless"]["rss_mb"] = round((cur or 0) / 1048576.0, 1)
            result["headless"]["rss_peak_mb"] = round(peak / 1048576.0, 1)
    finally:
        if proc.poll() is None:
            try:
                proc.terminate()
                proc.wait(timeout=5)
            except Exception:
                proc.kill()
        os.unlink(log.name)

    parent = os.path.dirname(os.path.abspath(args.out))
    if parent:
        os.makedirs(parent, exist_ok=True)
    with open(args.out, "w", encoding="utf-8") as f:
        json.dump(result, f, indent=2, ensure_ascii=False)
    print(json.dumps(result["headless"], ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
