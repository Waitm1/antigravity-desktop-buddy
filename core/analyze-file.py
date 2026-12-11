#!/usr/bin/env python3
"""
通用外部大模型拖放文件速读脚本
用法：python analyze-file.py <model_id> <file_path>
自动根据 discovered-models.json 与 mcp_config.json 读取对应模型的 OpenAI 兼容接口并总结文件，
把结果写入 data/last-file-summary.json，同时同步该模型的工作态、缓存命中率与余额。
"""

import json
import os
import sys
import time
import urllib.error
import urllib.request

CORE_DIR = os.path.dirname(os.path.abspath(__file__))
ROOT_DIR = os.path.dirname(CORE_DIR)
DATA_DIR = os.path.join(ROOT_DIR, "data")
os.makedirs(DATA_DIR, exist_ok=True)
if CORE_DIR not in sys.path:
    sys.path.insert(0, CORE_DIR)

import scanner  # noqa: E402

SUMMARY_PATH = os.path.join(DATA_DIR, "last-file-summary.json")
STATUS_PATH = os.path.join(DATA_DIR, "status.json")
MAX_CHARS = 24000


def update_model_status(model_id: str, patch: dict) -> None:
    st = scanner.load_json_safe(STATUS_PATH)
    ms = st.get("models")
    if not isinstance(ms, dict):
        ms = {}
    cur = ms.get(model_id)
    if not isinstance(cur, dict):
        cur = {}
    cur.update(patch)
    ms[model_id] = cur
    st["models"] = ms
    scanner.atomic_write_json(STATUS_PATH, st)


def read_file_content(file_path: str) -> tuple[str, str]:
    size = os.path.getsize(file_path)
    ext = os.path.splitext(file_path)[1].lower()
    binary_exts = {
        ".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp", ".ico",
        ".exe", ".dll", ".zip", ".rar", ".7z", ".mp3", ".mp4",
        ".avi", ".mov", ".pdf", ".docx", ".xlsx", ".pptx",
    }
    if ext in binary_exts:
        return "", f"该文件为二进制/富媒体格式（{ext or '未知'}，大小 {size/1024:.1f} KB），当前文本接口无法直接解析；如需分析图片/PDF，建议拖给左侧星核小猫（Antigravity）。"

    with open(file_path, "rb") as f:
        raw = f.read(128 * 1024)
    if b"\x00" in raw[:4096]:
        return "", f"检测到二进制内容（大小 {size/1024:.1f} KB），暂不支持直接读取该格式。"

    text = None
    for enc in ("utf-8-sig", "utf-8", "gb18030", "latin-1"):
        try:
            text = raw.decode(enc)
            break
        except Exception:
            continue
    if text is None:
        return "", "文件编码无法识别，暂无法读取内容。"

    note = ""
    if len(text) > MAX_CHARS:
        text = text[:MAX_CHARS]
        note = f"（文件较大，已截取前 {MAX_CHARS} 字符进行总结）"
    return text, note


def main() -> None:
    if len(sys.argv) < 3:
        return
    model_id = sys.argv[1].strip()
    file_path = sys.argv[2].strip().strip('"')
    filename = os.path.basename(file_path) or file_path

    discovered = scanner.load_json_safe(scanner.DISCOVERED_PATH)
    target = next((m for m in (discovered.get("models") or []) if m.get("id") == model_id), None)
    if not target:
        return

    display_name = target.get("display_name") or model_id
    mcp_srv = target.get("mcp_server") or ""
    api_key, base_url, active_model = scanner.get_mcp_credentials(mcp_srv)
    use_model = active_model or target.get("active_model") or model_id

    def write_out(summary: str = "", error: str = "") -> None:
        scanner.atomic_write_json(SUMMARY_PATH, {
            "seq": int(time.time() * 1000),
            "model_id": model_id,
            "display_name": display_name,
            "filename": filename,
            "path": file_path,
            "model": use_model,
            "summary": summary,
            "error": error,
        })

    if not os.path.exists(file_path):
        write_out(error="文件不存在或已被移动。")
        return
    if os.path.isdir(file_path):
        write_out(error="暂不支持直接拖入整个文件夹，请拖入单个代码或文档文件。")
        return
    if not api_key or not base_url:
        write_out(error=f"{display_name} 未在 mcp_config.json 中配置 OpenAI 兼容的 BASE_URL / API_KEY，暂不支持直接速读文件。")
        return

    content, note = read_file_content(file_path)
    if not content:
        write_out(summary=note)
        return

    update_model_status(model_id, {"state": "working", "active_model": use_model})
    usage_patch = {}
    try:
        url = base_url.rstrip("/")
        if not url.endswith("/chat/completions"):
            url = url + ("/chat/completions" if url.endswith("/v1") else "/v1/chat/completions")

        payload = {
            "model": use_model,
            "messages": [
                {
                    "role": "system",
                    "content": (
                        f"你是 {display_name} 文件速读助手。请用简洁清晰的中文总结用户喂给你的文件内容：\n"
                        "1. 一句话概括文件用途\n"
                        "2. 3~5 条核心要点\n"
                        "3. 如有明显问题或改进点，附 1~2 条简短建议\n"
                        "总字数控制在 280 字以内，排版清爽易读。"
                    ),
                },
                {"role": "user", "content": f"文件名：{filename} {note}\n\n文件内容如下：\n```\n{content}\n```"},
            ],
            "stream": False,
        }
        req = urllib.request.Request(
            url,
            data=json.dumps(payload).encode("utf-8"),
            headers={"Content-Type": "application/json", "Authorization": f"Bearer {api_key}"},
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=120) as resp:
            body = json.loads(resp.read().decode("utf-8"))

        usage = body.get("usage") or {}
        if isinstance(usage, dict) and usage:
            p_tok = int(usage.get("prompt_tokens") or 0)
            c_tok = int(usage.get("completion_tokens") or 0)
            hit_tok = int(usage.get("prompt_cache_hit_tokens") or (usage.get("prompt_tokens_details") or {}).get("cached_tokens") or 0)
            hit_rate = round(min(100.0, (hit_tok / p_tok) * 100.0), 1) if p_tok > 0 else 0.0
            usage_patch = {
                "prompt_tokens": p_tok,
                "completion_tokens": c_tok,
                "cache_hit_tokens": hit_tok,
                "cache_hit_rate": hit_rate,
            }

        choices = body.get("choices") or []
        msg = (choices[0].get("message") or {}) if choices else {}
        summary = (msg.get("content") or msg.get("reasoning_content") or "").strip()
        if note:
            summary = f"{note}\n\n{summary}"
        write_out(summary=summary or "（模型未返回正文内容）")
    except urllib.error.HTTPError as e:
        write_out(error=f"接口返回 HTTP {e.code}")
    except Exception as e:
        write_out(error=f"分析失败：{e}")
    finally:
        patch = {"state": "idle", "active_model": use_model}
        patch.update(usage_patch)
        update_model_status(model_id, patch)
        scanner.refresh_provider_balances(discovered)


if __name__ == "__main__":
    main()
