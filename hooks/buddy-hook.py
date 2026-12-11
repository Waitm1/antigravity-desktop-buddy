#!/usr/bin/env python3
"""
通用多模型桌面伴侣 —— Antigravity 生命周期钩子
监听 SessionStart / PreInvocation / PreToolUse / PostToolUse / Stop：
1. 自动确保透明桌面伴侣挂件已启动（不再依赖任何特定大模型 MCP 来拉起）
2. 启动或检测到 mcp_config.json 变更时自动扫描所有已接入的大模型 MCP
3. 零侵入监听任意外部大模型 MCP 的调用：自动切换其工作/睡眠状态并触发双角色纸飞机互传
4. 同步 Antigravity 自身工作态、上下文窗口、缓存命中率与近 7 天 / 5 小时本地配额分布
"""

import glob
import json
import os
import subprocess
import sys
import time
from datetime import datetime, timedelta, timezone

HOOKS_DIR = os.path.dirname(os.path.abspath(__file__))
ROOT_DIR = os.path.dirname(HOOKS_DIR)
CORE_DIR = os.path.join(ROOT_DIR, "core")
DATA_DIR = os.path.join(ROOT_DIR, "data")
os.makedirs(DATA_DIR, exist_ok=True)
if CORE_DIR not in sys.path:
    sys.path.insert(0, CORE_DIR)

import scanner  # noqa: E402

STATUS_PATH = os.path.join(DATA_DIR, "status.json")
PID_PATH = os.path.join(DATA_DIR, "overlay.pid")
QUOTA_CFG_PATH = os.path.join(ROOT_DIR, "config", "quota-config.json")
OVERLAY_SCRIPT = os.path.join(ROOT_DIR, "overlay", "buddy-overlay.ps1")
BRAIN_GLOB = os.path.expanduser(r"~\.gemini\antigravity\brain\*\.system_generated\logs\transcript.jsonl")


def is_pid_alive(pid: int) -> bool:
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
        return True
    except Exception:
        return False


def ensure_overlay_running() -> None:
    if os.name != "nt" or not os.path.exists(OVERLAY_SCRIPT):
        return
    try:
        if os.path.exists(PID_PATH):
            with open(PID_PATH, "r", encoding="utf-8") as f:
                old_pid = int((f.read() or "0").strip())
            if is_pid_alive(old_pid):
                return
    except Exception:
        pass
    try:
        flags = getattr(subprocess, "CREATE_NO_WINDOW", 0x08000000) | getattr(subprocess, "DETACHED_PROCESS", 0x00000008)
        subprocess.Popen(
            [
                "powershell.exe",
                "-NoProfile",
                "-STA",
                "-WindowStyle",
                "Hidden",
                "-ExecutionPolicy",
                "Bypass",
                "-File",
                OVERLAY_SCRIPT,
            ],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            creationflags=flags,
            close_fds=True,
        )
    except Exception:
        pass


def ensure_models_scanned(force: bool = False) -> dict:
    discovered = scanner.load_json_safe(scanner.DISCOVERED_PATH)
    cur_mtime = os.path.getmtime(scanner.MCP_CONFIG_PATH) if os.path.exists(scanner.MCP_CONFIG_PATH) else 0.0
    if force or not discovered.get("models") or abs(float(discovered.get("mcp_mtime") or 0.0) - cur_mtime) > 0.01:
        discovered = scanner.scan_connected_models()
    return discovered


def load_quota_limits() -> dict:
    defaults = {
        "gemini_5h_limit": 12500000.0,
        "gemini_7d_limit": 66000000.0,
        "other_5h_limit": 8000000.0,
        "other_7d_limit": 40000000.0,
    }
    cfg = scanner.load_json_safe(QUOTA_CFG_PATH)
    for k in defaults:
        if k in cfg:
            try:
                v = float(cfg[k])
                if v > 0:
                    defaults[k] = v
            except Exception:
                pass
    return defaults


def fmt_reset_delta(delta: timedelta) -> str:
    total_mins = max(0, int(delta.total_seconds() // 60))
    days = total_mins // (24 * 60)
    hours = (total_mins % (24 * 60)) // 60
    mins = total_mins % 60
    if days > 0:
        return f"{days}天 {hours}小时后重置"
    if hours > 0:
        return f"{hours}小时 {mins}分钟后重置"
    return f"{max(1, mins)}分钟后重置"


def compute_quota_distribution() -> dict:
    limits = load_quota_limits()
    now = datetime.now(timezone.utc)
    t5h = now - timedelta(hours=5)
    t7d = now - timedelta(days=7)
    cutoff_mtime = time.time() - (7 * 86400 + 3600)

    usage = {
        "gemini": {"5h": 0.0, "7d": 0.0, "oldest_5h": None, "oldest_7d": None},
        "other":  {"5h": 0.0, "7d": 0.0, "oldest_5h": None, "oldest_7d": None},
    }

    for fp in glob.glob(BRAIN_GLOB):
        try:
            if os.path.getmtime(fp) < cutoff_mtime:
                continue
            with open(fp, "r", encoding="utf-8", errors="replace") as f:
                for line in f:
                    if '"input_tokens"' not in line and '"output_tokens"' not in line:
                        continue
                    try:
                        obj = json.loads(line)
                    except Exception:
                        continue
                    m = str(obj.get("model") or "").lower()
                    if not m:
                        continue
                    ts_raw = obj.get("created_at")
                    if not ts_raw:
                        continue
                    try:
                        ts = datetime.fromisoformat(str(ts_raw).replace("Z", "+00:00"))
                    except Exception:
                        continue
                    if ts < t7d:
                        continue

                    grp = "gemini" if "gemini" in m else "other"
                    inp = float(obj.get("input_tokens") or 0)
                    cr = float(obj.get("cache_read_tokens") or 0)
                    out = float(obj.get("output_tokens") or 0)
                    weighted = inp + 4.0 * out + 0.1 * cr

                    usage[grp]["7d"] += weighted
                    if usage[grp]["oldest_7d"] is None or ts < usage[grp]["oldest_7d"]:
                        usage[grp]["oldest_7d"] = ts
                    if ts >= t5h:
                        usage[grp]["5h"] += weighted
                        if usage[grp]["oldest_5h"] is None or ts < usage[grp]["oldest_5h"]:
                            usage[grp]["oldest_5h"] = ts
        except Exception:
            continue

    def calc_left(used_val: float, limit_val: float) -> int:
        if limit_val <= 0:
            return 100
        return int(round(max(0.0, min(100.0, 100.0 - (used_val / limit_val) * 100.0))))

    g7_reset = fmt_reset_delta((usage["gemini"]["oldest_7d"] + timedelta(days=7)) - now) if usage["gemini"]["oldest_7d"] else ""
    g5_reset = fmt_reset_delta((usage["gemini"]["oldest_5h"] + timedelta(hours=5)) - now) if usage["gemini"]["oldest_5h"] else ""
    o7_reset = fmt_reset_delta((usage["other"]["oldest_7d"] + timedelta(days=7)) - now) if usage["other"]["oldest_7d"] else ""
    o5_reset = fmt_reset_delta((usage["other"]["oldest_5h"] + timedelta(hours=5)) - now) if usage["other"]["oldest_5h"] else ""

    return {
        "gemini_7d_left": calc_left(usage["gemini"]["7d"], limits["gemini_7d_limit"]),
        "gemini_7d_reset": g7_reset,
        "gemini_5h_left": calc_left(usage["gemini"]["5h"], limits["gemini_5h_limit"]),
        "gemini_5h_reset": g5_reset,
        "other_7d_left": calc_left(usage["other"]["7d"], limits["other_7d_limit"]),
        "other_7d_reset": o7_reset,
        "other_5h_left": calc_left(usage["other"]["5h"], limits["other_5h_limit"]),
        "other_5h_reset": o5_reset,
    }


def read_transcript_metrics(transcript_path: str) -> dict:
    metrics = {}
    if not transcript_path or not os.path.exists(transcript_path):
        return metrics
    try:
        size = os.path.getsize(transcript_path)
        read_bytes = min(size, 256 * 1024)
        with open(transcript_path, "rb") as f:
            if size > read_bytes:
                f.seek(size - read_bytes)
            chunk = f.read().decode("utf-8", errors="replace")

        lines = chunk.splitlines()
        if size > read_bytes and lines:
            lines = lines[1:]

        for line in reversed(lines):
            line = line.strip()
            if not line or '"input_tokens"' not in line:
                continue
            try:
                obj = json.loads(line)
            except Exception:
                continue
            inp = obj.get("input_tokens")
            if isinstance(inp, (int, float)) and (inp > 0 or (obj.get("cache_read_tokens") or 0) > 0):
                cache_read = int(obj.get("cache_read_tokens") or 0)
                total_ctx = int(inp) + cache_read
                out_tok = int(obj.get("output_tokens") or 0)
                hit_rate = round(min(100.0, (cache_read / total_ctx) * 100.0), 1) if total_ctx > 0 else 0.0
                metrics["input_tokens"] = total_ctx
                metrics["cache_read_tokens"] = cache_read
                metrics["output_tokens"] = out_tok
                metrics["cache_hit_rate"] = hit_rate
                metrics["context_limit"] = 512000
                if obj.get("model"):
                    metrics["model_from_log"] = str(obj["model"]).strip()
                break
    except Exception:
        pass
    return metrics


def match_mcp_model_id(discovered: dict, server_name: str) -> str:
    if not server_name:
        return ""
    s_low = server_name.strip().lower()
    for m in (discovered.get("models") or []):
        if m.get("is_host"):
            continue
        if str(m.get("mcp_server") or "").lower() == s_low or str(m.get("id") or "").lower() == s_low:
            return str(m["id"])
    return ""


def main() -> None:
    raw = ""
    try:
        raw = sys.stdin.read()
    except Exception:
        pass

    payload = {}
    if raw.strip():
        try:
            payload = json.loads(raw)
        except Exception:
            payload = {}

    event = str(payload.get("hookEventName") or "").strip()
    model_name = str(payload.get("modelName") or "").strip()
    transcript_path = str(payload.get("transcriptPath") or "").strip()

    discovered = ensure_models_scanned(force=(event == "SessionStart"))

    status = scanner.load_json_safe(STATUS_PATH)
    models_state = status.get("models")
    if not isinstance(models_state, dict):
        models_state = {}

    agy = models_state.get("antigravity")
    if not isinstance(agy, dict):
        agy = {"state": "idle", "active_model": "Antigravity"}

    if event == "PreInvocation":
        agy["state"] = "working"
        metrics = read_transcript_metrics(transcript_path)
        if metrics:
            for k, v in metrics.items():
                if k != "model_from_log":
                    agy[k] = v
            if not model_name and metrics.get("model_from_log"):
                model_name = metrics["model_from_log"]
        if model_name:
            agy["active_model"] = model_name
        try:
            agy["quota"] = compute_quota_distribution()
        except Exception:
            pass
        models_state["antigravity"] = agy

    elif event in ("Stop", "SessionStart"):
        agy["state"] = "idle"
        metrics = read_transcript_metrics(transcript_path)
        if metrics:
            for k, v in metrics.items():
                if k != "model_from_log":
                    agy[k] = v
            if not model_name and metrics.get("model_from_log"):
                model_name = metrics["model_from_log"]
        if model_name:
            agy["active_model"] = model_name
        try:
            agy["quota"] = compute_quota_distribution()
        except Exception:
            pass
        models_state["antigravity"] = agy

    elif event in ("PreToolUse", "PostToolUse"):
        tc = payload.get("toolCall") or {}
        tc_args = tc.get("args") or {}
        srv_name = str(tc_args.get("ServerName") or tc_args.get("serverName") or "").strip()
        target_id = match_mcp_model_id(discovered, srv_name)
        if target_id:
            cur = models_state.get(target_id)
            if not isinstance(cur, dict):
                cur = {}
            if event == "PreToolUse":
                cur["state"] = "working"
                status["plane"] = {
                    "from": "antigravity",
                    "to": target_id,
                    "seq": int(time.time() * 1000),
                }
            else:
                cur["state"] = "idle"
                status["plane"] = {
                    "from": target_id,
                    "to": "antigravity",
                    "seq": int(time.time() * 1000),
                }
            models_state[target_id] = cur

    status["models"] = models_state
    try:
        scanner.atomic_write_json(STATUS_PATH, status)
    except Exception:
        pass

    if event == "PreToolUse":
        sys.stdout.write('{"decision":"allow"}\n')
    else:
        sys.stdout.write("{}\n")
    sys.stdout.flush()


if __name__ == "__main__":
    main()
