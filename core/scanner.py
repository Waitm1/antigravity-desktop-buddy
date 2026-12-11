#!/usr/bin/env python3
"""
通用多模型 MCP 自动扫描引擎
扫描当前 Agent 的 mcp_config.json，自动识别已接入的大模型服务（过滤非模型工具 MCP），
生成 data/discovered-models.json 供桌面伴侣动态生成对应数量的独立形象。
"""

import json
import os
import re
import time
import urllib.request

CORE_DIR = os.path.dirname(os.path.abspath(__file__))
ROOT_DIR = os.path.dirname(CORE_DIR)
CONFIG_DIR = os.path.join(ROOT_DIR, "config")
AVATARS_DIR = os.path.join(ROOT_DIR, "avatars")
DATA_DIR = os.path.join(ROOT_DIR, "data")
os.makedirs(DATA_DIR, exist_ok=True)

REGISTRY_PATH = os.path.join(CONFIG_DIR, "provider-registry.json")
DEMO_CFG_PATH = os.path.join(CONFIG_DIR, "demo-mode.json")
DISCOVERED_PATH = os.path.join(DATA_DIR, "discovered-models.json")
STATUS_PATH = os.path.join(DATA_DIR, "status.json")
MCP_CONFIG_PATH = os.path.expanduser(r"~\.gemini\config\mcp_config.json")


def atomic_write_json(path: str, data: dict) -> None:
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
    os.replace(tmp, path)


def load_json_safe(path: str) -> dict:
    if not os.path.exists(path):
        return {}
    try:
        with open(path, "r", encoding="utf-8-sig") as f:
            obj = json.load(f)
        return obj if isinstance(obj, dict) else {}
    except Exception:
        return {}


def find_custom_avatar(model_id: str, provider_key: str) -> str:
    for name in (model_id, provider_key):
        if not name:
            continue
        for ext in (".png", ".jpg", ".jpeg"):
            p = os.path.join(AVATARS_DIR, f"{name}{ext}")
            if os.path.exists(p):
                return p
    return ""


def detect_env_fields(env: dict) -> tuple[str, str, str, str, bool]:
    """从 MCP env 中识别 (model_env_key, active_model, base_url, api_key, has_llm_hint)。"""
    model_key = ""
    active_model = ""
    base_url = ""
    api_key = ""
    has_llm_hint = False

    if not isinstance(env, dict):
        return model_key, active_model, base_url, api_key, has_llm_hint

    for k, v in env.items():
        ku = str(k).upper()
        vs = str(v or "").strip()
        if any(tok in ku for tok in ("DEFAULT_MODEL", "MODEL_NAME", "MODEL_ID")) or ku.endswith("_MODEL") or ku == "MODEL":
            if not model_key:
                model_key = str(k)
                active_model = vs
            has_llm_hint = True
        elif "BASE_URL" in ku or "API_BASE" in ku or "ENDPOINT" in ku or "OLLAMA_HOST" in ku:
            if not base_url and vs:
                base_url = vs.rstrip("/")
            if any(h in vs.lower() for h in ("deepseek", "openai", "anthropic", "moonshot", "dashscope", "bigmodel", "ollama", "v1")):
                has_llm_hint = True
        elif "API_KEY" in ku or ku.endswith("_KEY") or ku.endswith("_TOKEN"):
            if not api_key and vs and "YOUR_" not in vs.upper():
                api_key = vs

    return model_key, active_model, base_url, api_key, has_llm_hint


def scan_connected_models() -> dict:
    registry = load_json_safe(REGISTRY_PATH)
    providers = registry.get("providers") or {}
    non_llm_kw = [str(k).lower() for k in (registry.get("non_llm_mcp_keywords") or [])]
    fallback = registry.get("generic_fallback") or {
        "avatar_style": "generic_buddy",
        "accent": "#38BDF8",
        "secondary": "#A78BFA",
        "eat_prop": "rice",
        "context_limit": 128000,
    }

    models = []

    # 1) 始终包含宿主 Agent：Antigravity（星核小猫）
    agy_cfg = providers.get("antigravity") or {}
    models.append({
        "id": "antigravity",
        "mcp_server": "",
        "provider": "antigravity",
        "display_name": agy_cfg.get("display_name", "星核小猫"),
        "brand": agy_cfg.get("brand", "Antigravity"),
        "avatar_style": agy_cfg.get("avatar_style", "astro_cat"),
        "custom_avatar": find_custom_avatar("antigravity", "antigravity"),
        "accent": agy_cfg.get("accent", "#A78BFA"),
        "secondary": agy_cfg.get("secondary", "#34D399"),
        "eat_prop": agy_cfg.get("eat_prop", "paper"),
        "context_limit": int(agy_cfg.get("context_limit", 512000)),
        "is_host": True,
        "model_env_key": "",
        "active_model": "Antigravity",
        "models": [],
        "can_switch_model": False,
        "can_analyze_file": False,
        "balance_endpoint": "",
    })

    # 2) 扫描 mcp_config.json 中已接入的全部大模型 MCP
    mcp_cfg = load_json_safe(MCP_CONFIG_PATH)
    servers = mcp_cfg.get("mcpServers") or {}

    for srv_name, srv_val in servers.items():
        if not isinstance(srv_val, dict):
            continue
        if srv_val.get("disabled") is True or srv_val.get("enabled") is False:
            continue

        env = srv_val.get("env") or {}
        args_str = " ".join(str(a) for a in (srv_val.get("args") or []))
        search_blob = f"{srv_name} {args_str} {' '.join(str(k) for k in env.keys())} {' '.join(str(v) for v in env.values())}".lower()

        # 先排除明显属于非大模型的纯工具类 MCP
        srv_lower = str(srv_name).lower()
        if any(kw in srv_lower for kw in non_llm_kw):
            continue

        matched_provider = ""
        matched_cfg = None
        for p_key, p_cfg in providers.items():
            if p_key == "antigravity":
                continue
            kws = [str(k).lower() for k in (p_cfg.get("keywords") or [])]
            if any(kw in search_blob for kw in kws):
                matched_provider = p_key
                matched_cfg = p_cfg
                break

        model_key, active_model, base_url, api_key, has_llm_hint = detect_env_fields(env)

        # 既不匹配已知大模型品牌、也没有大模型特征 env 的工具 MCP 跳过
        if not matched_provider and not has_llm_hint:
            continue

        p_cfg = matched_cfg or fallback
        safe_id = re.sub(r"[^a-zA-Z0-9_-]+", "_", srv_lower).strip("_") or "llm"
        if matched_provider and safe_id == matched_provider:
            model_id = matched_provider
        else:
            model_id = safe_id

        default_models = list(p_cfg.get("default_models") or [])
        if not active_model:
            active_model = default_models[0]["id"] if default_models else srv_name
        elif not any(m.get("id") == active_model for m in default_models):
            default_models.insert(0, {"id": active_model, "desc": "当前配置模型"})

        models.append({
            "id": model_id,
            "mcp_server": str(srv_name),
            "provider": matched_provider or "custom",
            "display_name": p_cfg.get("display_name") or str(srv_name),
            "brand": p_cfg.get("brand") or str(srv_name),
            "avatar_style": p_cfg.get("avatar_style", "generic_buddy"),
            "custom_avatar": find_custom_avatar(model_id, matched_provider),
            "accent": p_cfg.get("accent", "#38BDF8"),
            "secondary": p_cfg.get("secondary", "#A78BFA"),
            "eat_prop": p_cfg.get("eat_prop", "rice"),
            "context_limit": int(p_cfg.get("context_limit", 128000)),
            "is_host": False,
            "model_env_key": model_key,
            "active_model": active_model,
            "models": default_models,
            "can_switch_model": bool(model_key and len(default_models) > 0),
            "can_analyze_file": bool(base_url and api_key),
            "balance_endpoint": str(p_cfg.get("balance_endpoint") or ""),
        })

    # 3) 若开启了体验模式（config/demo-mode.json），补充未接入的演示模型形象（不污染真实 mcp_config.json）
    demo_cfg = load_json_safe(DEMO_CFG_PATH)
    if demo_cfg.get("enabled") is True:
        existing_ids = {m["id"] for m in models}
        for p_key in (demo_cfg.get("providers") or ["openai", "claude", "kimi", "qwen"]):
            if p_key in existing_ids or p_key not in providers:
                continue
            p_cfg = providers[p_key]
            d_models = list(p_cfg.get("default_models") or [])
            act = d_models[0]["id"] if d_models else p_key
            models.append({
                "id": p_key,
                "mcp_server": "",
                "provider": p_key,
                "display_name": p_cfg.get("display_name") or p_key,
                "brand": p_cfg.get("brand") or p_key,
                "avatar_style": p_cfg.get("avatar_style", "generic_buddy"),
                "custom_avatar": find_custom_avatar(p_key, p_key),
                "accent": p_cfg.get("accent", "#38BDF8"),
                "secondary": p_cfg.get("secondary", "#A78BFA"),
                "eat_prop": p_cfg.get("eat_prop", "rice"),
                "context_limit": int(p_cfg.get("context_limit", 128000)),
                "is_host": False,
                "is_demo": True,
                "model_env_key": "",
                "active_model": act,
                "models": d_models,
                "can_switch_model": len(d_models) > 0,
                "can_analyze_file": False,
                "balance_endpoint": "",
            })

    mcp_mtime = os.path.getmtime(MCP_CONFIG_PATH) if os.path.exists(MCP_CONFIG_PATH) else 0.0
    result = {
        "scanned_at": int(time.time()),
        "mcp_mtime": mcp_mtime,
        "count": len(models),
        "models": models,
    }
    atomic_write_json(DISCOVERED_PATH, result)
    return result


def get_mcp_credentials(mcp_server: str) -> tuple[str, str, str]:
    """按需直接从 mcp_config.json 读取某个外部模型 MCP 的 (api_key, base_url, active_model)。"""
    cfg = load_json_safe(MCP_CONFIG_PATH)
    env = ((cfg.get("mcpServers") or {}).get(mcp_server) or {}).get("env") or {}
    _, active_model, base_url, api_key, _ = detect_env_fields(env)
    return api_key, base_url, active_model


def refresh_provider_balances(discovered: dict | None = None) -> dict:
    """为支持免费余额接口的已发现模型（如 DeepSeek）刷新实时余额，并写入 status.json。"""
    if discovered is None:
        discovered = load_json_safe(DISCOVERED_PATH)
    models = discovered.get("models") or []
    status = load_json_safe(STATUS_PATH)
    models_state = status.get("models")
    if not isinstance(models_state, dict):
        models_state = {}

    updated = {}
    for m in models:
        if m.get("is_host") or not m.get("balance_endpoint"):
            continue
        mid = m["id"]
        srv = m.get("mcp_server") or ""
        api_key, base_url, active_model = get_mcp_credentials(srv)
        if not api_key or not base_url:
            continue
        try:
            url = base_url.rstrip("/") + str(m["balance_endpoint"])
            req = urllib.request.Request(
                url,
                headers={"Authorization": f"Bearer {api_key}", "Accept": "application/json"},
                method="GET",
            )
            with urllib.request.urlopen(req, timeout=8) as resp:
                body = json.loads(resp.read().decode("utf-8"))
            infos = body.get("balance_infos") or []
            if infos:
                info = infos[0]
                cur = models_state.get(mid) or {}
                cur["balance"] = str(info.get("total_balance", "0.00"))
                cur["currency"] = str(info.get("currency", "CNY"))
                cur["granted_balance"] = str(info.get("granted_balance", "0.00"))
                cur["topped_up_balance"] = str(info.get("topped_up_balance", "0.00"))
                cur.setdefault("active_model", active_model or m.get("active_model", ""))
                cur.setdefault("state", "idle")
                models_state[mid] = cur
                updated[mid] = cur["balance"]
        except Exception:
            continue

    if updated:
        status["models"] = models_state
        atomic_write_json(STATUS_PATH, status)
    return updated


if __name__ == "__main__":
    res = scan_connected_models()
    bals = refresh_provider_balances(res)
    print(json.dumps({"count": res["count"], "ids": [m["id"] for m in res["models"]], "balances": bals}, ensure_ascii=False))
