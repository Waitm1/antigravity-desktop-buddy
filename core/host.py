#!/usr/bin/env python3
"""
桌面伴侣 —— 轻量生命周期宿主（纯伴侣托管，不含任何大模型接口）
职责：
1. 随 Antigravity 启动自动运行：扫描当前 Agent 接入的所有大模型 MCP 并刷新余额
2. 拉起透明多角色桌宠挂件 overlay/buddy-overlay.ps1 并保持其随 Antigravity 存活
3. 随 Antigravity 退出自动清理关闭挂件，后台零残留
"""

import atexit
import json
import os
import subprocess
import sys
import threading

if hasattr(sys.stdin, "reconfigure"):
    sys.stdin.reconfigure(encoding="utf-8")
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8")

CORE_DIR = os.path.dirname(os.path.abspath(__file__))
ROOT_DIR = os.path.dirname(CORE_DIR)
if CORE_DIR not in sys.path:
    sys.path.insert(0, CORE_DIR)

import scanner  # noqa: E402

OVERLAY_SCRIPT = os.path.join(ROOT_DIR, "overlay", "buddy-overlay.ps1")
_OVERLAY_PROC = None

TOOLS = [
    {
        "name": "rescan_models",
        "description": "重新扫描当前 Agent 已接入的大模型 MCP 并刷新桌面伴侣形象与余额。",
        "inputSchema": {"type": "object", "properties": {}},
    }
]


def start_overlay() -> None:
    global _OVERLAY_PROC
    if os.name != "nt" or not os.path.exists(OVERLAY_SCRIPT):
        return
    try:
        discovered = scanner.scan_connected_models()
        threading.Thread(target=scanner.refresh_provider_balances, args=(discovered,), daemon=True).start()
        flags = getattr(subprocess, "CREATE_NO_WINDOW", 0x08000000)
        _OVERLAY_PROC = subprocess.Popen(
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
        )
    except Exception:
        _OVERLAY_PROC = None


def stop_overlay() -> None:
    global _OVERLAY_PROC
    if _OVERLAY_PROC is not None:
        try:
            if _OVERLAY_PROC.poll() is None:
                _OVERLAY_PROC.terminate()
        except Exception:
            pass
        _OVERLAY_PROC = None


def send_response(obj: dict) -> None:
    sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def handle_request(req: dict) -> None:
    req_id = req.get("id")
    if req_id is None:
        return
    method = req.get("method", "")
    params = req.get("params") or {}

    if method == "initialize":
        send_response({
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "protocolVersion": params.get("protocolVersion") or "2024-11-05",
                "capabilities": {"tools": {}},
                "serverInfo": {"name": "desktop-buddy", "version": "2.0.0"},
            },
        })
        return
    if method == "ping":
        send_response({"jsonrpc": "2.0", "id": req_id, "result": {}})
        return
    if method == "tools/list":
        send_response({"jsonrpc": "2.0", "id": req_id, "result": {"tools": TOOLS}})
        return
    if method == "tools/call":
        name = params.get("name", "")
        if name == "rescan_models":
            res = scanner.scan_connected_models()
            bals = scanner.refresh_provider_balances(res)
            if _OVERLAY_PROC is None or _OVERLAY_PROC.poll() is not None:
                start_overlay()
            summary = f"已扫描完成，发现 {res['count']} 个可用模型：{', '.join(m['id'] for m in res['models'])}"
            if bals:
                summary += f"（余额已刷新：{bals}）"
            send_response({
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {"content": [{"type": "text", "text": summary}], "isError": False},
            })
            return
        send_response({"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": f"Unknown tool: {name}"}})
        return
    send_response({"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": f"Method not found: {method}"}})


def main() -> None:
    atexit.register(stop_overlay)
    start_overlay()
    try:
        for raw_line in sys.stdin:
            line = raw_line.strip()
            if not line:
                continue
            try:
                req = json.loads(line)
            except json.JSONDecodeError:
                continue
            if isinstance(req, dict):
                handle_request(req)
    finally:
        stop_overlay()


if __name__ == "__main__":
    main()
