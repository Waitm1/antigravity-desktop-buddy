#!/usr/bin/env python3
"""
桌面伴侣插件 1080P (1920x1080 @ 30fps, 30s) 精修提速版演示视频渲染器
- 100% 还原空闲睡眠（云朵枕头/呼吸/Zzz）与工作态（主形象发光机械键盘狂敲 / 外部模型笔记本握笔狂写）
- 放大清晰展示喂文件吃纸（折角白纸+纸屑）与吃米饭（热气米饭碗+筷子+饭粒）
- 紧凑明快的 30 秒节奏 + 原创轻松治愈系轻音乐 BGM（AAC 192kbps）
"""

import math
import os
import subprocess
import sys
import time
import wave
from typing import Dict, List, Optional, Tuple

import imageio_ffmpeg
import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
AVATAR_DIR = os.path.join(ROOT_DIR, "avatars")
OUT_PATH = os.path.join(ROOT_DIR, "桌面伴侣-功能演示视频.mp4")
BGM_PATH = os.path.join(ROOT_DIR, "data", "video_preview", "bgm_light.wav")

W, H = 1920, 1080
FPS = 30
TOTAL_SEC = 30.0
TOTAL_FRAMES = int(TOTAL_SEC * FPS)

FONT_REG = r"C:\Windows\Fonts\msyh.ttc"
FONT_BOLD = r"C:\Windows\Fonts\msyhbd.ttc"

_FONT_CACHE: Dict[Tuple[str, int], ImageFont.FreeTypeFont] = {}


def get_font(size: int, bold: bool = False) -> ImageFont.FreeTypeFont:
    key = (FONT_BOLD if bold else FONT_REG, size)
    if key not in _FONT_CACHE:
        _FONT_CACHE[key] = ImageFont.truetype(key[0], size)
    return _FONT_CACHE[key]


def hex_rgba(h: str, a: int = 255) -> Tuple[int, int, int, int]:
    h = h.lstrip("#")
    return (int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16), a)


def clamp(v: float, lo: float = 0.0, hi: float = 1.0) -> float:
    return max(lo, min(hi, v))


def ease_out_cubic(t: float) -> float:
    t = clamp(t)
    return 1.0 - (1.0 - t) ** 3


def ease_in_out_quad(t: float) -> float:
    t = clamp(t)
    return 2 * t * t if t < 0.5 else 1 - ((-2 * t + 2) ** 2) / 2


def lerp(a: float, b: float, t: float) -> float:
    return a + (b - a) * t


def generate_light_bgm(wav_path: str, duration: float = TOTAL_SEC, sr: int = 44100):
    """合成轻松愉快的治愈系 Lo-Fi 电钢琴 + 八音盒轻音乐（44.1kHz 立体声）"""
    os.makedirs(os.path.dirname(wav_path), exist_ok=True)
    n_samples = int(duration * sr)
    t_all = np.arange(n_samples, dtype=np.float64) / sr

    left = np.zeros(n_samples, dtype=np.float64)
    right = np.zeros(n_samples, dtype=np.float64)

    def midi_to_hz(m: float) -> float:
        return 440.0 * (2.0 ** ((m - 69.0) / 12.0))

    def add_epiano_note(start_s: float, dur_s: float, midi: float, amp: float, pan: float = 0.0):
        i0 = int(start_s * sr)
        i1 = min(n_samples, int((start_s + dur_s + 0.35) * sr))
        if i0 >= n_samples or i1 <= i0:
            return
        lt = np.arange(i1 - i0, dtype=np.float64) / sr
        f = midi_to_hz(midi)
        # 温暖电钢琴音色（基频 + 柔和泛音）
        sig = (
            1.0 * np.sin(2 * np.pi * f * lt)
            + 0.28 * np.sin(2 * np.pi * f * 2 * lt) * np.exp(-lt * 4.0)
            + 0.10 * np.sin(2 * np.pi * f * 3 * lt) * np.exp(-lt * 7.5)
        )
        attack = np.minimum(1.0, lt / 0.018)
        decay = np.exp(-lt * (1.8 / max(0.3, dur_s)))
        env = attack * decay
        wave_s = sig * env * amp
        gl = math.sqrt(0.5 * (1.0 - pan))
        gr = math.sqrt(0.5 * (1.0 + pan))
        left[i0:i1] += wave_s * gl
        right[i0:i1] += wave_s * gr

    def add_bell_note(start_s: float, midi: float, amp: float, pan: float = 0.0):
        i0 = int(start_s * sr)
        i1 = min(n_samples, int((start_s + 0.85) * sr))
        if i0 >= n_samples or i1 <= i0:
            return
        lt = np.arange(i1 - i0, dtype=np.float64) / sr
        f = midi_to_hz(midi)
        # 清脆轻快的八音盒/马林巴主旋律
        sig = (
            1.0 * np.sin(2 * np.pi * f * lt)
            + 0.22 * np.sin(2 * np.pi * f * 2.0 * lt) * np.exp(-lt * 9.0)
            + 0.08 * np.sin(2 * np.pi * f * 4.0 * lt) * np.exp(-lt * 16.0)
        )
        env = np.minimum(1.0, lt / 0.006) * np.exp(-lt * 4.2)
        wave_s = sig * env * amp
        gl = math.sqrt(0.5 * (1.0 - pan))
        gr = math.sqrt(0.5 * (1.0 + pan))
        left[i0:i1] += wave_s * gl
        right[i0:i1] += wave_s * gr

    def add_soft_perc(start_s: float, kind: str, amp: float):
        i0 = int(start_s * sr)
        dur = 0.12 if kind == "kick" else 0.05
        i1 = min(n_samples, int((start_s + dur) * sr))
        if i0 >= n_samples or i1 <= i0:
            return
        lt = np.arange(i1 - i0, dtype=np.float64) / sr
        if kind == "kick":
            freq = 115.0 * np.exp(-lt * 22.0) + 48.0
            sig = np.sin(2 * np.pi * np.cumsum(freq) / sr) * np.exp(-lt * 24.0) * amp
            left[i0:i1] += sig
            right[i0:i1] += sig
        else:
            # 轻柔木鱼/沙锤声
            rng = np.random.default_rng(int(start_s * 1000))
            noise = rng.standard_normal(i1 - i0)
            sig = noise * np.exp(-lt * 65.0) * amp * 0.45
            left[i0:i1] += sig * 0.9
            right[i0:i1] += sig * 1.1

    bpm = 116.0
    beat = 60.0 / bpm  # ~0.517s

    # 轻松明亮的 4 小节循环和弦进行：Cmaj7 -> Gmaj7 -> Am7 -> Fmaj7
    chords = [
        [48, 60, 64, 67, 71],  # Cmaj7
        [43, 59, 62, 67, 71],  # Gmaj7
        [45, 60, 64, 67, 72],  # Am7
        [41, 57, 60, 64, 69],  # Fmaj7
    ]
    # 轻快跳跃的 8 拍主旋律（八音盒）
    melody_pattern = [
        (0.0, 76), (0.5, 79), (1.0, 84), (1.5, 83), (2.0, 79), (3.0, 76),
        (4.0, 74), (4.5, 79), (5.0, 83), (5.5, 81), (6.0, 79), (7.0, 74),
        (8.0, 76), (8.5, 79), (9.0, 81), (9.5, 84), (10.0, 83), (11.0, 79),
        (12.0, 77), (12.5, 76), (13.0, 74), (13.5, 76), (14.0, 72), (15.0, 74),
    ]

    total_beats = int(duration / beat) + 2
    for b in range(total_beats):
        bar = (b // 4) % 4
        beat_in_bar = b % 4
        t_b = b * beat
        if t_b >= duration:
            break

        # 每小节第 1 拍和弦铺底 + 第 2.5 拍轻盈切分
        chord = chords[bar]
        if beat_in_bar == 0:
            add_epiano_note(t_b, beat * 3.6, chord[0], 0.16, 0.0)
            for idx, m in enumerate(chord[1:]):
                add_epiano_note(t_b + idx * 0.025, beat * 3.2, m, 0.085, -0.25 + idx * 0.17)
        elif beat_in_bar == 2:
            for idx, m in enumerate(chord[2:]):
                add_epiano_note(t_b + beat * 0.5 + idx * 0.02, beat * 1.2, m, 0.06, 0.2 - idx * 0.15)

        # 轻快节拍（不吵闹、有律动）
        if beat_in_bar in (0, 2):
            add_soft_perc(t_b, "kick", 0.15)
        add_soft_perc(t_b + beat * 0.5, "hat", 0.07)

    # 叠加八音盒主旋律（每 16 拍循环）
    loop_len = 16 * beat
    n_loops = int(duration / loop_len) + 2
    for lp in range(n_loops):
        base_t = lp * loop_len
        for mb, midi in melody_pattern:
            tm = base_t + mb * beat
            if 0.4 <= tm < duration - 1.2:
                pan = 0.25 * math.sin(mb * 0.7)
                add_bell_note(tm, midi, 0.125, pan)

    # 柔滑淡入(0.8s) + 淡出(1.8s)
    fade_in = np.minimum(1.0, t_all / 0.8)
    fade_out = np.minimum(1.0, np.maximum(0.0, (duration - t_all) / 1.8))
    env_master = fade_in * fade_out
    left *= env_master
    right *= env_master

    # 软限幅防爆音
    peak = max(1e-6, float(np.max(np.abs(np.concatenate([left, right])))))
    gain = 0.72 / peak if peak > 0.72 else 1.0
    left = np.clip(left * gain, -0.98, 0.98)
    right = np.clip(right * gain, -0.98, 0.98)

    pcm = np.empty((n_samples, 2), dtype=np.int16)
    pcm[:, 0] = (left * 32767.0).astype(np.int16)
    pcm[:, 1] = (right * 32767.0).astype(np.int16)

    with wave.open(wav_path, "wb") as wf:
        wf.setnchannels(2)
        wf.setsampwidth(2)
        wf.setframerate(sr)
        wf.writeframes(pcm.tobytes())


BUDDIES_CFG = [
    {"id": "antigravity", "name": "星核猫娘", "model": "Antigravity", "accent": "#A78BFA", "secondary": "#34D399", "file": "antigravity.png", "is_host": True, "base_pos": (365.0, 608.0)},
    {"id": "deepseek", "name": "大肥鱼", "model": "deepseek-flash", "accent": "#38BDF8", "secondary": "#FACC15", "file": "deepseek.png", "is_host": False, "base_pos": (645.0, 608.0)},
    {"id": "openai", "name": "白龙小O", "model": "gpt-4.1", "accent": "#10B981", "secondary": "#6EE7B7", "file": "openai.png", "is_host": False, "base_pos": (925.0, 608.0)},
    {"id": "claude", "name": "暖橘克劳", "model": "claude-sonnet-4", "accent": "#F59E0B", "secondary": "#FDE68A", "file": "claude.png", "is_host": False, "base_pos": (1205.0, 608.0)},
    {"id": "kimi", "name": "月光Kimi", "model": "kimi-k2", "accent": "#6366F1", "secondary": "#A5B4FC", "file": "kimi.png", "is_host": False, "base_pos": (1465.0, 608.0)},
    {"id": "qwen", "name": "青扇通义", "model": "qwen-max", "accent": "#3B82F6", "secondary": "#93C5FD", "file": "qwen.png", "is_host": False, "base_pos": (1715.0, 608.0)},
]


def load_avatars() -> Dict[str, Image.Image]:
    imgs = {}
    for cfg in BUDDIES_CFG:
        p = os.path.join(AVATAR_DIR, cfg["file"])
        im = Image.open(p).convert("RGBA")
        target_h = 188
        ratio = target_h / im.height
        im = im.resize((int(im.width * ratio), target_h), Image.Resampling.LANCZOS)
        imgs[cfg["id"]] = im
    return imgs


def make_desktop_background() -> Image.Image:
    bg = Image.new("RGBA", (W, H), (11, 13, 20, 255))
    glow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    gd.ellipse((-120, -160, 820, 560), fill=(99, 102, 241, 46))
    gd.ellipse((1160, -120, 2060, 620), fill=(56, 189, 248, 38))
    gd.ellipse((540, 420, 1460, 1180), fill=(139, 92, 246, 32))
    glow = glow.filter(ImageFilter.GaussianBlur(110))
    bg = Image.alpha_composite(bg, glow)

    d = ImageDraw.Draw(bg)
    win_l, win_t, win_r, win_b = 96, 48, 1824, 910
    d.rounded_rectangle((win_l, win_t, win_r, win_b), radius=20, fill=(18, 20, 29, 242), outline=(46, 52, 68, 255), width=2)
    d.rounded_rectangle((win_l, win_t, win_r, win_t + 50), radius=20, fill=(23, 26, 37, 255))
    d.rectangle((win_l + 1, win_t + 30, win_r - 1, win_t + 50), fill=(23, 26, 37, 255))
    d.line((win_l, win_t + 50, win_r, win_t + 50), fill=(40, 45, 60, 255), width=1)

    for idx, col in enumerate([(248, 113, 113, 220), (251, 191, 36, 220), (52, 211, 153, 220)]):
        cx, cy = win_l + 28 + idx * 22, win_t + 25
        d.ellipse((cx - 6, cy - 6, cx + 6, cy + 6), fill=col)

    d.text((win_l + 104, win_t + 14), "Antigravity · 多模型智能协作工作台", font=get_font(17, bold=True), fill=(226, 232, 240, 235))

    side_r = win_l + 240
    d.rectangle((win_l + 2, win_t + 51, side_r, win_b - 2), fill=(15, 17, 25, 255))
    d.line((side_r, win_t + 50, side_r, win_b), fill=(38, 43, 58, 255), width=1)
    d.text((win_l + 22, win_t + 74), "最近会话", font=get_font(14, bold=True), fill=(138, 148, 168, 220))
    sessions = [
        ("● 多模型桌面伴侣开发", True),
        ("   足球社区 UI 流畅度优化", False),
        ("   DeepSeek MCP 接口联调", False),
        ("   自动扫描模型架构设计", False),
    ]
    for i, (label, active) in enumerate(sessions):
        y0 = win_t + 108 + i * 44
        if active:
            d.rounded_rectangle((win_l + 14, y0, side_r - 14, y0 + 36), radius=9, fill=(36, 42, 62, 255), outline=(124, 92, 250, 160), width=1)
            d.text((win_l + 24, y0 + 8), label, font=get_font(14, bold=True), fill=(241, 245, 249, 255))
        else:
            d.text((win_l + 24, y0 + 8), label, font=get_font(14), fill=(148, 163, 184, 210))

    chat_l, chat_r = side_r + 48, win_r - 48
    d.rounded_rectangle((chat_r - 580, win_t + 82, chat_r, win_t + 140), radius=14, fill=(40, 48, 72, 220), outline=(74, 86, 120, 190), width=1)
    d.text((chat_r - 556, win_t + 98), "请调度多模型协同完成视频分析、文案润色与方案整合。", font=get_font(17), fill=(241, 245, 249, 245))

    d.rounded_rectangle((chat_l, win_t + 162, chat_l + 760, win_t + 258), radius=14, fill=(26, 30, 44, 210), outline=(50, 58, 78, 190), width=1)
    d.text((chat_l + 22, win_t + 178), "Antigravity · 自动调度已就绪", font=get_font(15, bold=True), fill=(167, 139, 250, 255))
    d.text((chat_l + 22, win_t + 206), "已自动识别 6 位已接入模型伴侣，空闲睡眠 / 工作写字敲键盘", font=get_font(15), fill=(203, 213, 225, 220))
    d.text((chat_l + 22, win_t + 229), "以及跨模型纸飞机协作均在桌面实时可视化。", font=get_font(15), fill=(203, 213, 225, 220))

    ib_l, ib_t, ib_r, ib_b = chat_l, win_b - 118, chat_r, win_b - 26
    d.rounded_rectangle((ib_l, ib_t, ib_r, ib_b), radius=16, fill=(24, 27, 38, 250), outline=(58, 66, 88, 255), width=1)
    d.text((ib_l + 24, ib_t + 20), "给 Antigravity 发送指令，或直接把桌面文件拖给上方的任意模型伴侣…", font=get_font(16), fill=(120, 130, 152, 220))
    d.rounded_rectangle((ib_r - 86, ib_b - 44, ib_r - 16, ib_b - 12), radius=9, fill=(124, 58, 237, 255))
    d.text((ib_r - 66, ib_b - 38), "发送", font=get_font(14, bold=True), fill=(255, 255, 255, 255))
    return bg


def make_intro_background() -> Image.Image:
    bg = Image.new("RGBA", (W, H), (10, 12, 20, 255))
    glow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    gd.ellipse((120, 60, 1080, 860), fill=(124, 58, 237, 68))
    gd.ellipse((860, 120, 1840, 920), fill=(14, 165, 233, 56))
    gd.ellipse((520, 440, 1400, 1120), fill=(16, 185, 129, 36))
    glow = glow.filter(ImageFilter.GaussianBlur(120))
    bg = Image.alpha_composite(bg, glow)
    d = ImageDraw.Draw(bg)
    for i in range(42):
        sx, sy = (i * 197 + 83) % W, (i * 131 + 47) % H
        r = 1.5 + (i % 3) * 0.9
        d.ellipse((sx - r, sy - r, sx + r, sy + r), fill=(226, 232, 240, 70 + (i * 23) % 120))
    return bg


def draw_four_point_star(draw: ImageDraw.ImageDraw, cx: float, cy: float, r: float, color: Tuple[int, int, int, int]):
    pts = [
        (cx, cy - r), (cx + r * 0.28, cy - r * 0.28), (cx + r, cy),
        (cx + r * 0.28, cy + r * 0.28), (cx, cy + r), (cx - r * 0.28, cy + r * 0.28),
        (cx - r, cy), (cx - r * 0.28, cy - r * 0.28),
    ]
    draw.polygon(pts, fill=color)


def draw_heart(draw: ImageDraw.ImageDraw, cx: float, cy: float, size: float, color: Tuple[int, int, int, int]):
    draw.ellipse((cx - size * 0.52, cy - size * 0.42, cx + size * 0.04, cy + size * 0.14), fill=color)
    draw.ellipse((cx - size * 0.04, cy - size * 0.42, cx + size * 0.52, cy + size * 0.14), fill=color)
    draw.polygon([(cx - size * 0.50, cy - size * 0.04), (cx + size * 0.50, cy - size * 0.04), (cx, cy + size * 0.56)], fill=color)


def draw_cursor(overlay: Image.Image, x: float, y: float, clicking: bool = False):
    d = ImageDraw.Draw(overlay)
    if clicking:
        d.ellipse((x - 22, y - 22, x + 22, y + 22), outline=(56, 189, 248, 220), width=3)
        d.ellipse((x - 11, y - 11, x + 11, y + 11), fill=(56, 189, 248, 80))
    pts = [(x, y), (x, y + 28), (x + 7, y + 22), (x + 13, y + 33), (x + 17, y + 31), (x + 11, y + 20), (x + 20, y + 20)]
    d.polygon(pts, fill=(255, 255, 255, 255), outline=(15, 23, 42, 255))


def draw_sleep_pillow(d: ImageDraw.ImageDraw, cx: float, cy: float, opacity: float):
    """空闲睡眠态：柔和云朵枕头"""
    a = int(235 * opacity)
    py = cy + 82
    d.ellipse((cx - 64, py - 14, cx - 16, py + 16), fill=(239, 246, 255, a), outline=(147, 197, 253, a), width=2)
    d.ellipse((cx - 32, py - 20, cx + 32, py + 18), fill=(239, 246, 255, a), outline=(147, 197, 253, a), width=2)
    d.ellipse((cx + 16, py - 14, cx + 64, py + 16), fill=(239, 246, 255, a), outline=(147, 197, 253, a), width=2)
    d.rounded_rectangle((cx - 56, py - 4, cx + 56, py + 16), radius=10, fill=(239, 246, 255, a))


def draw_host_keyboard_work(d: ImageDraw.ImageDraw, cx: float, cy: float, t: float, opacity: float):
    """主形象 Antigravity 工作态：发光机械键盘 + 双爪高频狂敲"""
    a = int(250 * opacity)
    ky = cy + 64
    # 键盘底座
    d.rounded_rectangle((cx - 68, ky, cx + 68, ky + 34), radius=7, fill=(30, 27, 75, a), outline=(56, 189, 248, a), width=2)
    # 闪烁发光按键
    kp = int(t * 14) % 3
    key_cols = [
        (52, 211, 153, a) if kp == 0 else (76, 29, 149, a),
        (56, 189, 248, a) if kp == 1 else (76, 29, 149, a),
        (52, 211, 153, a) if kp == 2 else (76, 29, 149, a),
        (56, 189, 248, a) if kp == 0 else (76, 29, 149, a),
        (52, 211, 153, a) if kp == 1 else (76, 29, 149, a),
    ]
    for idx, kc in enumerate(key_cols):
        kx = cx - 58 + idx * 23
        d.rounded_rectangle((kx, ky + 6, kx + 18, ky + 15), radius=2, fill=kc)
    # 空格发光条
    d.rounded_rectangle((cx - 38, ky + 20, cx + 38, ky + 27), radius=2, fill=(56, 189, 248, int(a * 0.9)))
    # 两只小爪子交替狂敲！
    ly = ky + 2 + 8.0 * math.sin(t * 38.0)
    ry = ky + 2 - 8.0 * math.sin(t * 38.0)
    d.ellipse((cx - 48, ly, cx - 20, ly + 17), fill=(221, 214, 254, a), outline=(76, 29, 149, a), width=2)
    d.ellipse((cx + 20, ry, cx + 48, ry + 17), fill=(221, 214, 254, a), outline=(76, 29, 149, a), width=2)


def draw_external_notebook_work(d: ImageDraw.ImageDraw, cx: float, cy: float, t: float, accent: str, opacity: float):
    """外部模型工作态：斜放笔记本 + 握笔高频狂写"""
    a = int(250 * opacity)
    ny = cy + 62
    # 白色斜放笔记本
    nb_pts = [(cx - 66, ny + 26), (cx - 42, ny - 6), (cx + 42, ny + 2), (cx + 22, ny + 34)]
    d.polygon(nb_pts, fill=(255, 255, 255, a), outline=hex_rgba(accent, a))
    d.line((cx - 36, ny + 6, cx + 18, ny + 11), fill=(147, 197, 253, a), width=3)
    d.line((cx - 44, ny + 16, cx + 10, ny + 21), fill=hex_rgba(accent, a), width=3)
    # 握笔高频左右狂写！
    px = cx - 6 + 14.0 * math.sin(t * 28.0)
    py = ny + 12 + 3.5 * math.cos(t * 28.0)
    pen_pts = [(px - 2, py + 4), (px + 24, py - 34), (px + 33, py - 28), (px + 7, py + 9), (px - 5, py + 11)]
    d.polygon(pen_pts, fill=hex_rgba(accent, a), outline=(255, 255, 255, a))
    # 握笔小圆手
    d.ellipse((px + 4, py - 14, px + 24, py + 6), fill=(255, 245, 237, a), outline=(46, 40, 66, a), width=2)


def draw_eat_animation(d: ImageDraw.ImageDraw, cx: float, cy: float, is_host: bool, eat_u: float, accent: str):
    """大号超清晰：吃一张纸（Antigravity） / 吃一碗米饭（外部模型）"""
    if eat_u < 0.0 or eat_u > 1.0:
        return
    if eat_u < 0.80:
        u = eat_u / 0.80
        # 0..0.30 从上方飞到嘴边；0.30..1.0 在嘴边大口咀嚼缩小
        if u < 0.30:
            p = u / 0.30
            ey = cy - 110 + p * 116
            es = 1.15 - 0.08 * p
            chomp = 0.0
        else:
            p = (u - 0.30) / 0.70
            chomp = abs(math.sin(p * math.pi * 4.5))
            ey = cy + 6 + 7.0 * chomp
            es = max(0.22, 1.07 * (1.0 - 0.78 * p))

        if is_host:
            # 超清晰大号折角白纸（带紫边和文字横线）
            pw, ph = 58 * es, 72 * es
            x0, y0, x1, y1 = cx - pw / 2, ey - ph / 2, cx + pw / 2, ey + ph / 2
            fold = 16 * es
            paper_pts = [(x0, y0), (x1 - fold, y0), (x1, y0 + fold), (x1, y1), (x0, y1)]
            d.polygon(paper_pts, fill=(255, 255, 255, 255), outline=(109, 40, 217, 255))
            d.polygon([(x1 - fold, y0), (x1 - fold, y0 + fold), (x1, y0 + fold)], fill=(221, 214, 254, 255), outline=(109, 40, 217, 255))
            for k in range(3):
                ly = y0 + (24 + k * 14) * es
                if ly < y1 - 6:
                    d.line((x0 + 10 * es, ly, x1 - (14 if k == 2 else 10) * es, ly), fill=(148, 163, 184, 255), width=max(2, int(3 * es)))
        else:
            # 超清晰大号热气米饭碗 + 高高米饭堆 + 筷子
            rw = 84 * es
            # 白色热气曲线
            if u < 0.65:
                st_a = int(220 * (1.0 - u / 0.65))
                d.arc((cx - 22 * es, ey - 58 * es, cx - 6 * es, ey - 32 * es), 90, 270, fill=(224, 242, 254, st_a), width=3)
                d.arc((cx + 2 * es, ey - 62 * es, cx + 18 * es, ey - 36 * es), 90, 270, fill=(224, 242, 254, st_a), width=3)
            # 筷子
            d.line((cx + 6 * es, ey - 24 * es, cx + 52 * es, ey - 46 * es), fill=(217, 119, 6, 255), width=max(2, int(4 * es)))
            d.line((cx + 8 * es, ey - 16 * es, cx + 54 * es, ey - 34 * es), fill=(245, 158, 11, 255), width=max(2, int(4 * es)))
            # 高高堆起的白米饭
            d.pieslice((cx - rw * 0.46, ey - rw * 0.44, cx + rw * 0.46, ey + rw * 0.34), 180, 360, fill=(255, 255, 255, 255), outline=(148, 163, 184, 255), width=2)
            # 蓝瓷饭碗
            d.pieslice((cx - rw * 0.50, ey - rw * 0.36, cx + rw * 0.50, ey + rw * 0.56), 0, 180, fill=hex_rgba(accent, 255), outline=(30, 58, 138, 255), width=3)
            d.arc((cx - rw * 0.38, ey + rw * 0.04, cx + rw * 0.38, ey + rw * 0.34), 15, 165, fill=(186, 230, 253, 255), width=3)

        # 咀嚼飞出的纸屑 / 饭粒
        if u >= 0.30:
            cu = (u - 0.30) / 0.70
            ca = int(250 * (1.0 - cu))
            for side in (-1, 1):
                fx = cx + side * (22 + 44 * cu)
                fy = ey - 10 - 26 * math.sin(cu * math.pi) + 14 * cu
                d.ellipse((fx - 5, fy - 4, fx + 5, fy + 4), fill=(255, 255, 255, ca), outline=hex_rgba(accent, ca), width=1)
    else:
        su = (eat_u - 0.80) / 0.20
        sa = int(255 * (1.0 - su))
        draw_four_point_star(d, cx, cy - 76 - 26 * su, 22, (250, 204, 21, sa))
        draw_four_point_star(d, cx - 32, cy - 58 - 18 * su, 12, hex_rgba(accent, sa))


def draw_buddy(
    frame: Image.Image,
    avatar_img: Image.Image,
    cfg: dict,
    cx: float,
    cy: float,
    t: float,
    *,
    model_text: Optional[str] = None,
    state: str = "idle",
    opacity: float = 1.0,
    scale_x: float = 1.0,
    scale_y: float = 1.0,
    angle: float = 0.0,
    enter_u: float = 1.0,
    drop_ring: bool = False,
    emote: Optional[Tuple[str, str, float]] = None,
    eat_u: float = -1.0,
    show_sleep_props: bool = True,
):
    if opacity <= 0.01:
        return

    ov = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(ov)
    acc, sec = cfg["accent"], cfg["secondary"]

    # 1) 星光蹦出特效
    if 0.0 < enter_u < 1.0:
        r1p = clamp(enter_u / 0.78)
        r1 = 26 + 115 * ease_out_cubic(r1p)
        a1 = int(245 * (1.0 - r1p))
        if a1 > 2:
            d.ellipse((cx - r1, cy - r1, cx + r1, cy + r1), outline=hex_rgba(acc, a1), width=4)
        if enter_u > 0.08:
            r2p = clamp((enter_u - 0.08) / 0.74)
            r2 = 18 + 92 * ease_out_cubic(r2p)
            a2 = int(215 * (1.0 - r2p))
            if a2 > 2:
                d.ellipse((cx - r2, cy - r2, cx + r2, cy + r2), outline=hex_rgba(sec, a2), width=3)
        sp = clamp(enter_u / 0.85)
        se = ease_out_cubic(sp)
        sa = int(255 * (sp / 0.2 if sp < 0.2 else clamp(1.0 - (sp - 0.2) / 0.8)))
        if sa > 5:
            for (dx, dy), col in zip([(-1.0, -0.95), (1.05, -0.82), (-0.9, 0.78), (0.95, 0.72)], ["#FACC15", acc, sec, "#FFFFFF"]):
                draw_four_point_star(d, cx + dx * 96 * se, cy + dy * 88 * se, 12.0 * (1.0 - 0.35 * sp), hex_rgba(col, sa))

    # 2) 拖拽文件高亮圈
    if drop_ring:
        d.rounded_rectangle((cx - 108, cy - 122, cx + 108, cy + 106), radius=28, fill=hex_rgba(acc, 46), outline=hex_rgba(acc, 240), width=3)

    # 3) 空闲态底层云朵枕头（真实睡眠感！）
    if state != "working" and show_sleep_props and opacity > 0.5:
        draw_sleep_pillow(d, cx, cy, opacity)
    else:
        d.ellipse((cx - 56 * scale_x, cy + 76, cx + 56 * scale_x, cy + 94), fill=(0, 0, 0, int(75 * opacity)))

    # 4) 角色立绘缩放与旋转
    w_s = max(4, int(avatar_img.width * scale_x))
    h_s = max(4, int(avatar_img.height * scale_y))
    im = avatar_img.resize((w_s, h_s), Image.Resampling.LANCZOS)
    if abs(angle) > 0.2:
        im = im.rotate(-angle, resample=Image.Resampling.BICUBIC, expand=True)
    if opacity < 0.99:
        alpha = im.getchannel("A").point(lambda v: int(v * opacity))
        im.putalpha(alpha)

    ov.alpha_composite(im, (int(cx - im.width / 2), int(cy - im.height / 2 + 4)))

    # 5) 工作态真实前景道具（主形象敲发光键盘 / 外部模型拿笔狂写笔记本）
    if state == "working" and opacity > 0.65:
        if cfg["is_host"]:
            draw_host_keyboard_work(d, cx, cy, t, opacity)
        else:
            draw_external_notebook_work(d, cx, cy, t, acc, opacity)
        sp_op = int((0.45 + 0.55 * abs(math.sin(t * 7.5))) * 255 * opacity)
        draw_four_point_star(d, cx - 78, cy - 66, 13, (250, 204, 21, sp_op))
        draw_four_point_star(d, cx + 78, cy - 52, 9, hex_rgba(sec, sp_op))
    elif opacity > 0.65 and show_sleep_props:
        # 睡眠呼吸泡泡 + 飘动 Zzz
        br = math.sin(t * 2.4 + cx * 0.01)
        bub_r = 9.0 + 3.0 * br
        d.ellipse((cx + 30 - bub_r, cy + 4 - bub_r, cx + 30 + bub_r, cy + 4 + bub_r), fill=(186, 230, 253, int(115 * opacity)), outline=(224, 242, 254, int(200 * opacity)), width=2)
        zu = (t * 0.55 + cx * 0.002) % 1.0
        za = int(math.sin(zu * math.pi) * 235 * opacity)
        if za > 10:
            d.text((cx - 82, cy - 56 - zu * 24), "z", font=get_font(19, bold=True), fill=hex_rgba(acc, za))
        zu2 = (zu + 0.48) % 1.0
        za2 = int(math.sin(zu2 * math.pi) * 235 * opacity)
        if za2 > 10:
            d.text((cx - 98, cy - 78 - zu2 * 24), "Z", font=get_font(23, bold=True), fill=hex_rgba(sec, za2))

    # 6) 顶部模型名胶囊
    m_txt = model_text or cfg["model"]
    font_pill = get_font(16, bold=True)
    tb = d.textbbox((0, 0), m_txt, font=font_pill)
    pw = (tb[2] - tb[0]) + 38
    pl, pt = cx - pw / 2, cy - 128 - (1.0 - scale_y) * 20
    pa = int(242 * opacity)
    d.rounded_rectangle((pl, pt, pl + pw, pt + 30), radius=15, fill=(22, 24, 34, pa), outline=(62, 70, 90, pa), width=1)
    d.ellipse((pl + 11, pt + 10, pl + 21, pt + 20), fill=hex_rgba("#FACC15" if state == "working" else acc, pa))
    d.text((pl + 28, pt + 4), m_txt, font=font_pill, fill=(236, 240, 248, pa))

    # 7) 吃纸 / 吃米饭前景动画
    if 0.0 <= eat_u <= 1.0:
        draw_eat_animation(d, cx, cy, cfg["is_host"], eat_u, acc)

    # 8) 表情气泡
    if emote is not None:
        sym, ecol, eu = emote
        if 0.0 <= eu <= 1.0:
            ea = int(255 * (eu / 0.18 if eu < 0.18 else (clamp((1.0 - eu) / 0.28) if eu > 0.72 else 1.0)))
            bx, by = cx + 62, cy - 104 - 22 * eu
            d.rounded_rectangle((bx - 20, by - 16, bx + 20, by + 16), radius=12, fill=(24, 27, 38, int(ea * 0.92)), outline=hex_rgba(acc, ea), width=2)
            if sym == "heart":
                draw_heart(d, bx, by, 18, hex_rgba(ecol, ea))
            elif sym == "star":
                draw_four_point_star(d, bx, by, 10, hex_rgba(ecol, ea))
            else:
                f_em = get_font(18, bold=True)
                tb = d.textbbox((0, 0), sym, font=f_em)
                d.text((bx - (tb[2] - tb[0]) / 2, by - (tb[3] - tb[1]) / 2 - 2), sym, font=f_em, fill=hex_rgba(ecol, ea))

    frame.alpha_composite(ov)


def draw_paper_plane(frame: Image.Image, p0: Tuple[float, float], p1: Tuple[float, float], u: float, accent: str, secondary: str, label: str = ""):
    if u < 0.0 or u > 1.38:
        return
    ov = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(ov)
    sx, sy = p0
    ex, ey = p1
    dist = math.hypot(ex - sx, ey - sy)
    arc_h = max(95.0, min(205.0, dist * 0.34))
    cx, cy = (sx + ex) * 0.5, min(sy, ey) - arc_h

    if u <= 1.0:
        eu = ease_in_out_quad(u)
        steps = 26
        for i in range(steps):
            t0, t1 = (i / steps) * eu, ((i + 0.55) / steps) * eu
            if t1 <= t0:
                continue
            x0 = (1 - t0) ** 2 * sx + 2 * (1 - t0) * t0 * cx + t0 ** 2 * ex
            y0 = (1 - t0) ** 2 * sy + 2 * (1 - t0) * t0 * cy + t0 ** 2 * ey
            x1 = (1 - t1) ** 2 * sx + 2 * (1 - t1) * t1 * cx + t1 ** 2 * ex
            y1 = (1 - t1) ** 2 * sy + 2 * (1 - t1) * t1 * cy + t1 ** 2 * ey
            d.line((x0, y0, x1, y1), fill=hex_rgba(accent, int(205 * (i / steps) * (1.0 - 0.2 * u))), width=4)

        omu = 1.0 - eu
        px = omu * omu * sx + 2 * omu * eu * cx + eu * eu * ex
        py = omu * omu * sy + 2 * omu * eu * cy + eu * eu * ey
        dx = 2 * omu * (cx - sx) + 2 * eu * (ex - cx)
        dy = 2 * omu * (cy - sy) + 2 * eu * (ey - cy)
        ang = math.atan2(dy, dx)
        sc = 1.15 + 0.25 * math.sin(eu * math.pi)

        def rot_pt(lx: float, ly: float) -> Tuple[float, float]:
            return (px + (lx * math.cos(ang) - ly * math.sin(ang)) * sc, py + (lx * math.sin(ang) + ly * math.cos(ang)) * sc)

        d.polygon([rot_pt(-18, -11), rot_pt(20, 0), rot_pt(-8, 1)], fill=hex_rgba(accent, 255), outline=(255, 255, 255, 220))
        d.polygon([rot_pt(-8, 1), rot_pt(20, 0), rot_pt(-5, 6)], fill=hex_rgba(secondary, 255), outline=(30, 27, 75, 220))
        d.polygon([rot_pt(-14, 12), rot_pt(20, 0), rot_pt(-5, 6)], fill=hex_rgba(accent, 230), outline=(255, 255, 255, 200))

        if label:
            f_lb = get_font(15, bold=True)
            tb = d.textbbox((0, 0), label, font=f_lb)
            lw = tb[2] - tb[0] + 22
            d.rounded_rectangle((px - lw / 2, py - 42, px + lw / 2, py - 14), radius=11, fill=(18, 22, 34, 235), outline=hex_rgba(accent, 225), width=1)
            d.text((px - (tb[2] - tb[0]) / 2, py - 38), label, font=f_lb, fill=(241, 245, 249, 255))
    else:
        bu = clamp((u - 1.0) / 0.35)
        r = 16 + 44 * ease_out_cubic(bu)
        a = int(240 * (1.0 - bu))
        d.ellipse((ex - r, ey - r, ex + r, ey + r), outline=hex_rgba(secondary, a), width=3)
        draw_four_point_star(d, ex, ey - 8 * bu, 16 * (1.0 - 0.3 * bu), (250, 204, 21, a))
        draw_four_point_star(d, ex - 24 * bu, ey - 20 * bu, 9, hex_rgba(accent, a))
        draw_four_point_star(d, ex + 26 * bu, ey + 18 * bu, 9, (255, 255, 255, a))

    frame.alpha_composite(ov)


def draw_ring_gauge(d: ImageDraw.ImageDraw, cx: float, cy: float, r: float, pct: float, col: str, alpha: int = 255):
    bbox = (cx - r, cy - r, cx + r, cy + r)
    d.ellipse(bbox, outline=(56, 62, 74, alpha), width=3)
    if pct > 0:
        d.arc(bbox, start=-90, end=-90 + 360.0 * clamp(pct / 100.0), fill=hex_rgba(col, alpha), width=3)


def draw_model_picker_popup(frame: Image.Image, anchor_x: float, anchor_y: float, selected_id: str, hover_id: str, alpha: float):
    if alpha <= 0.02:
        return
    ov = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(ov)
    a = int(255 * clamp(alpha))
    cw, ch = 286, 178
    x0, y0 = anchor_x - cw / 2, anchor_y - ch - 148
    d.rounded_rectangle((x0, y0, x0 + cw, y0 + ch), radius=14, fill=(22, 24, 31, int(a * 0.96)), outline=(48, 54, 68, a), width=2)
    d.text((x0 + 18, y0 + 14), "切换 DeepSeek 模型", font=get_font(14, bold=True), fill=(139, 148, 166, a))

    for idx, (mid, desc) in enumerate([("deepseek-v4-pro", "深度推理旗舰 · 代码与架构分析"), ("deepseek-flash", "极速响应 · 轻量化日常协作")]):
        iy = y0 + 46 + idx * 60
        is_sel, is_hov = mid == selected_id, mid == hover_id
        bg = (36, 41, 56, a) if is_sel else ((32, 37, 50, a) if is_hov else (0, 0, 0, 0))
        bd = (56, 189, 248, a) if is_sel else ((70, 80, 102, a) if is_hov else (0, 0, 0, 0))
        d.rounded_rectangle((x0 + 12, iy, x0 + cw - 12, iy + 52), radius=10, fill=bg, outline=bd, width=1)
        d.text((x0 + 24, iy + 7), mid, font=get_font(15, bold=is_sel), fill=(238, 242, 248, a))
        d.text((x0 + 24, iy + 29), desc, font=get_font(12), fill=(122, 130, 148, a))
        if is_sel:
            cx_k, cy_k = x0 + cw - 30, iy + 26
            d.line([(cx_k - 6, cy_k), (cx_k - 1, cy_k + 5), (cx_k + 7, cy_k - 5)], fill=(56, 189, 248, a), width=3)
    frame.alpha_composite(ov)


def draw_telemetry_popup(frame: Image.Image, anchor_x: float, anchor_y: float, kind: str, alpha: float):
    if alpha <= 0.02:
        return
    ov = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(ov)
    a = int(255 * clamp(alpha))
    if kind == "antigravity":
        cw, ch = 356, 336
        x0, y0 = anchor_x - cw / 2 + 40, anchor_y - ch - 146
        d.rounded_rectangle((x0, y0, x0 + cw, y0 + ch), radius=14, fill=(20, 22, 28, int(a * 0.97)), outline=(45, 51, 64, a), width=2)
        d.text((x0 + 18, y0 + 14), "上下文窗口", font=get_font(13), fill=(140, 148, 166, a))
        d.text((x0 + 18, y0 + 34), "已用 27%", font=get_font(17, bold=True), fill=(241, 245, 249, a))
        d.text((x0 + 178, y0 + 38), "137.5K / 512K tokens", font=get_font(13), fill=(140, 148, 166, a))
        bx, by, bw = x0 + 18, y0 + 66, cw - 36
        d.rounded_rectangle((bx, by, bx + bw, by + 9), radius=4, fill=(44, 49, 62, a))
        d.rounded_rectangle((bx, by, bx + bw * 0.27, by + 9), radius=4, fill=(127, 135, 150, a))
        d.rounded_rectangle((bx, by, bx + bw * 0.22, by + 9), radius=4, fill=(212, 216, 226, a))
        for i, (lb, val, dc) in enumerate([("缓存命中上下文", "118.8K", (212, 216, 226, a)), ("新增上下文", "18.7K", (127, 135, 150, a)), ("剩余可用", "374.5K", (53, 59, 71, a))]):
            ry = y0 + 86 + i * 22
            d.ellipse((x0 + 18, ry + 5, x0 + 27, ry + 14), fill=dc)
            d.text((x0 + 34, ry), lb, font=get_font(13), fill=(203, 213, 225, a))
            d.text((x0 + cw - 72, ry), val, font=get_font(13, bold=True), fill=(241, 245, 249, a))
        d.line((x0 + 18, y0 + 158, x0 + cw - 18, y0 + 158), fill=(42, 48, 60, a), width=1)
        d.text((x0 + 18, y0 + 166), "模型配额分布（本地估算）", font=get_font(13, bold=True), fill=(140, 148, 166, a))
        for i, (ql, qp, qv, qc, qsub) in enumerate([("Gemini 7天额度", "剩余 82%", 82, "#34D399", "6天22小时后重置"), ("Gemini 5小时额度", "剩余 36%", 36, "#34D399", "3小时11分钟后重置"), ("Claude & GPT 7天额度", "剩余 100%", 100, "#34D399", "")]):
            qy = y0 + 194 + i * 44
            d.text((x0 + 18, qy), ql, font=get_font(13, bold=True), fill=(226, 232, 240, a))
            if qsub:
                d.text((x0 + 18, qy + 18), qsub, font=get_font(11), fill=(130, 138, 156, a))
            d.text((x0 + cw - 108, qy + 2), qp, font=get_font(13, bold=True), fill=(241, 245, 249, a))
            draw_ring_gauge(d, x0 + cw - 28, qy + 11, 10, qv, qc, a)
    else:
        cw, ch = 330, 232
        x0, y0 = anchor_x - cw / 2, anchor_y - ch - 146
        d.rounded_rectangle((x0, y0, x0 + cw, y0 + ch), radius=14, fill=(20, 22, 28, int(a * 0.97)), outline=(45, 51, 64, a), width=2)
        d.text((x0 + 18, y0 + 14), "DeepSeek 实时遥测", font=get_font(13, bold=True), fill=(56, 189, 248, a))
        d.text((x0 + 18, y0 + 40), "账户可用余额", font=get_font(13), fill=(140, 148, 166, a))
        d.text((x0 + cw - 92, y0 + 36), "¥ 10.15", font=get_font(20, bold=True), fill=(52, 211, 153, a))
        d.line((x0 + 18, y0 + 74, x0 + cw - 18, y0 + 74), fill=(42, 48, 60, a), width=1)
        d.text((x0 + 18, y0 + 84), "上下文窗口 · 已用 14.2%", font=get_font(14, bold=True), fill=(241, 245, 249, a))
        bx, by, bw = x0 + 18, y0 + 112, cw - 36
        d.rounded_rectangle((bx, by, bx + bw, by + 8), radius=4, fill=(44, 49, 62, a))
        d.rounded_rectangle((bx, by, bx + bw * 0.142, by + 8), radius=4, fill=(56, 189, 248, a))
        for i, (k, v) in enumerate([("缓存命中率", "91.4%"), ("最近输入 / 输出", "18.2K / 1.4K"), ("当前启用模型", "deepseek-v4-pro")]):
            sy = y0 + 132 + i * 28
            d.text((x0 + 18, sy), k, font=get_font(13), fill=(148, 163, 184, a))
            d.text((x0 + cw - 128, sy), v, font=get_font(13, bold=True), fill=(241, 245, 249, a))
    frame.alpha_composite(ov)


def draw_toast_or_summary(frame: Image.Image, anchor_x: float, anchor_y: float, mode: str, alpha: float):
    if alpha <= 0.02:
        return
    ov = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(ov)
    a = int(255 * clamp(alpha))
    if mode in ("toast_agy", "toast_switch"):
        msg = "[已吃下纸张] 设计稿.pdf · 已自动粘贴至 Antigravity 对话框" if mode == "toast_agy" else "[已切换] DeepSeek 调用模型：deepseek-v4-pro（已同步 MCP）"
        col = (167, 139, 250, a) if mode == "toast_agy" else (56, 189, 248, a)
        f = get_font(15, bold=True)
        tb = d.textbbox((0, 0), msg, font=f)
        tw = tb[2] - tb[0] + 34
        x0 = anchor_x - tw / 2 + (40 if mode == "toast_agy" else 0)
        y0 = anchor_y - 188
        d.rounded_rectangle((x0, y0, x0 + tw, y0 + 38), radius=12, fill=(22, 24, 34, int(a * 0.96)), outline=col, width=2)
        d.text((x0 + 17, y0 + 8), msg, font=f, fill=(241, 245, 249, a))
    elif mode == "summary_ds":
        cw, ch = 376, 192
        x0, y0 = anchor_x - cw / 2 + 40, anchor_y - ch - 148
        d.rounded_rectangle((x0, y0, x0 + cw, y0 + ch), radius=14, fill=(20, 22, 30, int(a * 0.97)), outline=(56, 189, 248, a), width=2)
        d.text((x0 + 18, y0 + 14), "DeepSeek 文件总结 · 需求文档.md", font=get_font(14, bold=True), fill=(56, 189, 248, a))
        for i, ln in enumerate(["• 核心目标：零内置大模型的通用桌宠插件", "• 关键亮点：自动扫描 MCP、多角色并发渲染", "• 交互能力：纸飞机通信、拖入文件直传总结", "• 建议：支持一键导出标准插件包便于共享"]):
            d.text((x0 + 18, y0 + 46 + i * 25), ln, font=get_font(13), fill=(226, 232, 240, a))
        d.rounded_rectangle((x0 + cw - 150, y0 + ch - 36, x0 + cw - 82, y0 + ch - 10), radius=7, fill=(37, 99, 235, a))
        d.text((x0 + cw - 132, y0 + ch - 32), "复制", font=get_font(12, bold=True), fill=(255, 255, 255, a))
        d.rounded_rectangle((x0 + cw - 72, y0 + ch - 36, x0 + cw - 14, y0 + ch - 10), radius=7, fill=(46, 52, 68, a))
        d.text((x0 + cw - 57, y0 + ch - 32), "关闭", font=get_font(12), fill=(203, 213, 225, a))
    frame.alpha_composite(ov)


def draw_hud_and_subtitle(frame: Image.Image, chapter: str, title: str, subtitle: str, accent: str):
    ov = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(ov)
    if chapter:
        fc = get_font(15, bold=True)
        tb = d.textbbox((0, 0), chapter, font=fc)
        cw = tb[2] - tb[0] + 42
        cx0, cy0 = 1824 - cw - 20, 56
        d.rounded_rectangle((cx0, cy0, cx0 + cw, cy0 + 34), radius=17, fill=(18, 22, 34, 245), outline=hex_rgba(accent, 220), width=2)
        d.ellipse((cx0 + 14, cy0 + 12, cx0 + 24, cy0 + 22), fill=hex_rgba(accent, 255))
        d.text((cx0 + 32, cy0 + 6), chapter, font=fc, fill=(241, 245, 249, 255))

    if title or subtitle:
        bar_w, bar_h = 1280, 112
        bx0, by0 = (W - bar_w) / 2, H - bar_h - 32
        d.rounded_rectangle((bx0, by0, bx0 + bar_w, by0 + bar_h), radius=18, fill=(14, 17, 26, 236), outline=(54, 62, 84, 232), width=2)
        d.rounded_rectangle((bx0 + 18, by0 + 20, bx0 + 25, by0 + bar_h - 20), radius=4, fill=hex_rgba(accent, 255))
        d.text((bx0 + 44, by0 + 18), title, font=get_font(26, bold=True), fill=(248, 250, 252, 255))
        d.text((bx0 + 44, by0 + 58), subtitle, font=get_font(20), fill=(196, 206, 222, 255))
    frame.alpha_composite(ov)


def render_video():
    t0_wall = time.time()
    generate_light_bgm(BGM_PATH, duration=TOTAL_SEC)
    avatars = load_avatars()
    desktop_bg = make_desktop_background()
    intro_bg = make_intro_background()

    ffmpeg_exe = imageio_ffmpeg.get_ffmpeg_exe()
    cmd = [
        ffmpeg_exe,
        "-y",
        "-f", "rawvideo",
        "-vcodec", "rawvideo",
        "-s", f"{W}x{H}",
        "-pix_fmt", "rgb24",
        "-r", str(FPS),
        "-i", "-",
        "-i", BGM_PATH,
        "-c:v", "libx264",
        "-preset", "medium",
        "-crf", "18",
        "-pix_fmt", "yuv420p",
        "-c:a", "aac",
        "-b:a", "192k",
        "-shortest",
        "-movflags", "+faststart",
        OUT_PATH,
    ]
    proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)

    keyframe_times = {
        20.0: "kf_v2_work_actions.png",
        24.6: "kf_v2_eat_paper.png",
        26.8: "kf_v2_eat_rice.png",
    }
    kf_dir = os.path.join(ROOT_DIR, "data", "video_preview")
    os.makedirs(kf_dir, exist_ok=True)
    saved_kf = set()

    for f_idx in range(TOTAL_FRAMES):
        t = f_idx / FPS

        # 0.0 - 2.2s：紧凑片头
        if t < 2.2:
            frame = intro_bg.copy()
            d = ImageDraw.Draw(frame)
            in_a = ease_out_cubic(clamp(t / 0.5))
            out_a = 1.0 - ease_out_cubic(clamp((t - 1.8) / 0.4))
            a = clamp(in_a * out_a)
            ai = int(255 * a)
            for i, cfg in enumerate(BUDDIES_CFG):
                bx = 340 + i * 248
                by = 305 + math.sin(t * 3.0 + i * 0.9) * 10
                draw_buddy(frame, avatars[cfg["id"]], cfg, bx, by, t, opacity=ease_out_cubic(clamp((t - i * 0.05) / 0.35)) * out_a, scale_x=0.86, scale_y=0.86, show_sleep_props=False)
            ft1 = get_font(62, bold=True)
            t1 = "桌面伴侣 · Antigravity 多模型桌宠插件"
            tb1 = d.textbbox((0, 0), t1, font=ft1)
            d.text(((W - (tb1[2] - tb1[0])) / 2, 520 + (1 - in_a) * 20), t1, font=ft1, fill=(248, 250, 252, ai))
            ft2 = get_font(28)
            t2 = "零内置大模型 · 自动扫描适配 · 可视化多模型实时协作"
            tb2 = d.textbbox((0, 0), t2, font=ft2)
            d.text(((W - (tb2[2] - tb2[0])) / 2, 610 + (1 - in_a) * 20), t2, font=ft2, fill=(165, 180, 252, ai))

        # 28.6 - 30.0s：干脆片尾
        elif t >= 28.6:
            frame = intro_bg.copy()
            d = ImageDraw.Draw(frame)
            ai = int(255 * ease_out_cubic(clamp((t - 28.6) / 0.4)))
            ft1 = get_font(54, bold=True)
            t1 = "桌面伴侣 · 让多模型协作触手可及"
            tb1 = d.textbbox((0, 0), t1, font=ft1)
            d.text(((W - (tb1[2] - tb1[0])) / 2, 440), t1, font=ft1, fill=(248, 250, 252, ai))
            ft2 = get_font(24)
            t2 = "自动适配任意已接入大模型 MCP · 独立透明悬浮 · 随客户端同生共死"
            tb2 = d.textbbox((0, 0), t2, font=ft2)
            d.text(((W - (tb2[2] - tb2[0])) / 2, 530), t2, font=ft2, fill=(148, 163, 184, ai))

        # 2.2 - 28.6s：紧凑高速全功能演示
        else:
            frame = desktop_bg.copy()
            pos = {c["id"]: list(c["base_pos"]) for c in BUDDIES_CFG}
            model_override = {c["id"]: c["model"] for c in BUDDIES_CFG}
            states = {c["id"]: "idle" for c in BUDDIES_CFG}
            opacities = {c["id"]: 1.0 for c in BUDDIES_CFG}
            scales = {c["id"]: [1.0, 1.0] for c in BUDDIES_CFG}
            angles = {c["id"]: 0.0 for c in BUDDIES_CFG}
            enter_us = {c["id"]: 1.0 for c in BUDDIES_CFG}
            drop_rings = {c["id"]: False for c in BUDDIES_CFG}
            emotes: Dict[str, Optional[Tuple[str, str, float]]] = {c["id"]: None for c in BUDDIES_CFG}
            eat_us = {c["id"]: -1.0 for c in BUDDIES_CFG}

            cursor_pos = None
            cursor_click = False
            picker_args = None
            telemetry_args = None
            toast_args = None
            planes: List[Tuple[str, str, float, str]] = []
            drag_file_badge = None
            chat_attached = False

            # 默认空闲睡眠呼吸
            for i, c in enumerate(BUDDIES_CFG):
                bid = c["id"]
                br = math.sin(t * 2.4 + i * 0.85)
                pos[bid][1] += -3.2 * br
                scales[bid] = [1.0 + 0.015 * br, 0.96 + 0.022 * br]
                angles[bid] = 0.0 if c["is_host"] else (2.4 - 0.9 * br)

            if t >= 12.0:
                model_override["deepseek"] = "deepseek-v4-pro"

            # 01: 星光蹦出出场 (2.2 - 5.6s)
            if 2.2 <= t < 5.6:
                chapter = "01 / 06 · 自动扫描 & 星光出场"
                title = "零配置自动扫描 · 依次展开星光圆环弹性出场"
                sub = "打开软件自动识别已接入大模型，主形象带头间隔 0.15s 接力蹦出，空闲时趴云朵枕头睡觉"
                accent = "#A78BFA"
                lt = t - 2.2
                for i, c in enumerate(BUDDIES_CFG):
                    bid = c["id"]
                    st_t, dur = 0.25 + i * 0.13, 0.56
                    if lt < st_t:
                        opacities[bid], enter_us[bid] = 0.0, 0.0
                    elif lt < st_t + dur:
                        eu = (lt - st_t) / dur
                        enter_us[bid] = eu
                        opacities[bid] = clamp(eu / 0.22)
                        if eu < 0.44:
                            eo = ease_out_cubic(eu / 0.44)
                            scales[bid] = [0.12 + 1.02 * eo, 0.12 + 0.96 * eo]
                        elif eu < 0.72:
                            p = (eu - 0.44) / 0.28
                            scales[bid] = [1.14 - 0.20 * math.sin(p * math.pi * 0.5), 1.08 - 0.11 * math.sin(p * math.pi * 0.5)]
                        else:
                            p = (eu - 0.72) / 0.28
                            scales[bid] = [0.94 + 0.06 * p, 0.97 + 0.03 * p]
                        angles[bid] = 9.0 * math.sin(((eu - 0.30) / 0.70) * math.pi * 2.0) * (1.0 - (eu - 0.30) / 0.70) if eu > 0.30 else -4.0 * (1.0 - eu / 0.30)

            # 02: 自由拖拽 & 防重叠贴贴 (5.6 - 9.6s)
            elif 5.6 <= t < 9.6:
                chapter = "02 / 06 · 自由拖拽 & 贴贴互动"
                title = "独立自由拖拽 · 防重叠碰撞 & 近距离歪头贴贴"
                sub = "每个形象独立记忆屏幕坐标，靠近时自动肩并肩防重叠，并触发歪头贴贴、爱心与音符呼应"
                accent = "#F472B6"
                lt = t - 5.6
                if lt < 0.45:
                    u = ease_in_out_quad(lt / 0.45)
                    cursor_pos = (lerp(920, 645, u), lerp(440, 608, u))
                elif lt < 1.35:
                    u = ease_in_out_quad((lt - 0.45) / 0.90)
                    dx = lerp(645, 505, u)
                    pos["deepseek"] = [dx, 606.0]
                    cursor_pos, cursor_click = (dx, 606.0), True
                else:
                    pos["deepseek"] = [505.0, pos["deepseek"][1] - 2.0]
                    if lt < 2.0:
                        u = ease_out_cubic((lt - 1.35) / 0.65)
                        cursor_pos = (lerp(505, 760, u), lerp(606, 440, u))

                if lt >= 1.38:
                    nw = math.sin(clamp((lt - 1.38) / 0.75) * math.pi)
                    angles["antigravity"] = 5.0 + 11.0 * nw
                    angles["deepseek"] = -5.0 - 11.0 * nw
                    pos["antigravity"][0] += 11.0 * nw
                    pos["deepseek"][0] -= 11.0 * nw
                    if lt < 1.7:
                        bu = (lt - 1.38) / 0.32
                        pos["antigravity"][1] -= 15 * math.sin(bu * math.pi)
                        pos["deepseek"][1] -= 15 * math.sin(bu * math.pi)
                    if lt < 2.75:
                        eu = (lt - 1.38) / 1.37
                        emotes["antigravity"] = ("heart", "#F472B6", eu)
                        emotes["deepseek"] = ("heart", "#FB7185", eu)
                    else:
                        emotes["antigravity"] = ("♪", "#A78BFA", clamp((lt - 2.75) / 1.15))
                        if lt >= 3.0:
                            emotes["deepseek"] = ("♫", "#38BDF8", clamp((lt - 3.0) / 0.95))

            # 03: 点击切换调用模型 (9.6 - 13.4s)
            elif 9.6 <= t < 13.4:
                chapter = "03 / 06 · 点击切换调用模型"
                title = "点击形象弹出 Antigravity 同款选择器 · 一键热切换调用模型"
                sub = "点击任意外部模型形象即可切换调用版本，顶部胶囊与 MCP 配置实时同步生效"
                accent = "#38BDF8"
                lt = t - 9.6
                if lt < 0.45:
                    u = ease_in_out_quad(lt / 0.45)
                    cursor_pos = (lerp(820, 645, u), lerp(440, 600, u))
                elif lt < 0.65:
                    cursor_pos, cursor_click = (645, 600), True
                elif lt < 2.1:
                    u = ease_in_out_quad(clamp((lt - 0.65) / 0.85))
                    cursor_pos = (645, lerp(600, 355, u))
                    picker_args = (645, 608, "deepseek-flash", "deepseek-v4-pro" if lt > 1.3 else "", ease_out_cubic(clamp((lt - 0.65) / 0.2)))
                elif lt < 2.55:
                    cursor_pos, cursor_click = (645, 355), lt < 2.4
                    picker_args = (645, 608, "deepseek-v4-pro" if lt >= 2.3 else "deepseek-flash", "deepseek-v4-pro", 1.0)
                elif lt < 2.85:
                    picker_args = (645, 608, "deepseek-v4-pro", "", 1.0 - clamp((lt - 2.55) / 0.3))
                    pos["deepseek"][1] -= 14 * math.sin(((lt - 2.55) / 0.3) * math.pi)
                else:
                    emotes["deepseek"] = ("star", "#38BDF8", clamp((lt - 2.75) / 1.0))
                    toast_args = (645, 608, "toast_switch", ease_out_cubic(clamp((lt - 2.75) / 0.22)))

            # 04: 悬停中文实时遥测 (13.4 - 17.6s)
            elif 13.4 <= t < 17.6:
                chapter = "04 / 06 · 中文实时遥测面板"
                title = "悬停查看中文遥测 · 上下文窗口 / 余额 / 7日与5小时配额"
                sub = "0 额外 Token 消耗：悬停主形象查看本地配额圆环，悬停外部模型实时显示账户余额"
                accent = "#34D399"
                lt = t - 13.4
                if lt < 2.15:
                    u = ease_in_out_quad(clamp(lt / 0.4))
                    cursor_pos = (lerp(645, 365, u), lerp(440, 600, u))
                    if lt > 0.35:
                        telemetry_args = (365, 608, "antigravity", ease_out_cubic(clamp((lt - 0.35) / 0.22)) * (1.0 - clamp((lt - 1.9) / 0.25)))
                else:
                    u = ease_in_out_quad(clamp((lt - 2.15) / 0.4))
                    cursor_pos = (lerp(365, 645, u), 600)
                    if lt > 2.5:
                        telemetry_args = (645, 608, "deepseek", ease_out_cubic(clamp((lt - 2.5) / 0.22)) * (1.0 - clamp((lt - 3.95) / 0.25)))

            # 05: 纸飞机多模型协作 + 真实敲键盘 / 握笔狂写动作！(17.6 - 23.6s)
            elif 17.6 <= t < 23.6:
                chapter = "05 / 06 · 工作动作 & 纸飞机协作"
                title = "真实工作态动效（敲键盘 / 握笔狂写）· 彩色纸飞机实时接力"
                sub = "主形象敲击发光键盘并行派发给 GPT 与 Kimi 握笔处理 → Claude 整合 → 回传主形象定稿"
                accent = "#F59E0B"
                lt = t - 17.6

                # 0.0-1.3: 主形象狂敲发光键盘并派发 2 架纸飞机
                if lt < 1.35:
                    states["antigravity"] = "working"
                if 0.2 <= lt <= 1.25:
                    planes.append(("antigravity", "openai", (lt - 0.2) / 0.78, "发送视频分析"))
                if 0.38 <= lt <= 1.43:
                    planes.append(("antigravity", "kimi", (lt - 0.38) / 0.78, "发送文案润色"))

                # 0.95-2.65: GPT & Kimi 接机后拿笔狂写笔记本！
                if 0.95 <= lt < 2.65:
                    states["openai"] = "working"
                if 1.15 <= lt < 2.85:
                    states["kimi"] = "working"

                # 2.55-3.65: GPT & Kimi 汇总飞向 Claude
                if 2.55 <= lt <= 3.60:
                    planes.append(("openai", "claude", (lt - 2.55) / 0.78, "视频分析意见"))
                if 2.75 <= lt <= 3.80:
                    planes.append(("kimi", "claude", (lt - 2.75) / 0.78, "文案修改意见"))

                # 3.3-4.65: Claude 拿笔狂写整合方案！
                if 3.30 <= lt < 4.65:
                    states["claude"] = "working"

                # 4.55-5.55: Claude 丢暖橘纸飞机回传 Antigravity
                if 4.55 <= lt <= 5.55:
                    planes.append(("claude", "antigravity", (lt - 4.55) / 0.75, "整合方案回传"))

                # 5.2-6.0: Antigravity 接机狂敲键盘最终定稿！
                if lt >= 5.2:
                    states["antigravity"] = "working"
                    emotes["antigravity"] = ("star", "#34D399", clamp((lt - 5.2) / 0.8))

                # 真实工作俯身律动
                for c in BUDDIES_CFG:
                    bid = c["id"]
                    if states[bid] == "working":
                        pos[bid][1] += 2.5 + 3.2 * math.sin(t * 18.0)
                        angles[bid] = (2.0 + 2.2 * math.sin(t * 18.0)) if c["is_host"] else (-6.5 - 3.5 * math.sin(t * 17.0))
                        scales[bid] = [1.0, 1.0]

            # 06: 拖拽文件喂食：吃一张纸(主形象) / 吃一碗米饭(外部模型) (23.6 - 27.8s)
            elif 23.6 <= t < 27.8:
                chapter = "06 / 06 · 拖拽文件喂食交互"
                title = "拖拽文件喂食 · 喂主形象吃纸贴入对话框 / 喂外部模型吃米饭总结"
                sub = "拖给 Antigravity 大口吃掉一张纸并直传输入框，拖给 DeepSeek 吃掉一碗米饭并弹出总结卡"
                accent = "#A78BFA"
                lt = t - 23.6
                # Part A (0.0-2.0s): 拖 设计稿.pdf 给 Antigravity -> 大口吃纸！
                if lt < 0.65:
                    u = ease_in_out_quad(lt / 0.65)
                    cx_f, cy_f = lerp(160, 365, u), lerp(440, 595, u)
                    cursor_pos, cursor_click = (cx_f, cy_f), True
                    drag_file_badge = (cx_f + 16, cy_f - 28, "[PDF] 设计稿.pdf", "#A78BFA")
                    if u > 0.65:
                        drop_rings["antigravity"] = True
                elif lt < 1.95:
                    eat_us["antigravity"] = (lt - 0.65) / 1.30
                    # 咀嚼动作身体微晃
                    if eat_us["antigravity"] < 0.8:
                        angles["antigravity"] = 6.5 * math.sin(lt * 24.0)
                        pos["antigravity"][1] -= 5.0 * abs(math.sin(lt * 16.0))
                    chat_attached = lt > 1.25
                    toast_args = (365, 608, "toast_agy", ease_out_cubic(clamp((lt - 0.9) / 0.22)))
                else:
                    chat_attached = True

                # Part B (2.0-4.2s): 拖 需求文档.md 给 DeepSeek -> 狂炫一碗米饭！
                if 2.0 <= lt < 2.65:
                    u = ease_in_out_quad((lt - 2.0) / 0.65)
                    cx_f, cy_f = lerp(160, 645, u), lerp(480, 595, u)
                    cursor_pos, cursor_click = (cx_f, cy_f), True
                    drag_file_badge = (cx_f + 16, cy_f - 28, "[MD] 需求文档.md", "#38BDF8")
                    if u > 0.65:
                        drop_rings["deepseek"] = True
                elif 2.65 <= lt < 3.95:
                    eat_us["deepseek"] = (lt - 2.65) / 1.30
                    if eat_us["deepseek"] < 0.8:
                        angles["deepseek"] = 6.5 * math.sin(lt * 24.0)
                        pos["deepseek"][1] -= 5.0 * abs(math.sin(lt * 16.0))
                    if lt > 3.45:
                        toast_args = (645, 608, "summary_ds", ease_out_cubic(clamp((lt - 3.45) / 0.25)))
                elif lt >= 3.95:
                    toast_args = (645, 608, "summary_ds", 1.0)

            # 27.8 - 28.6s: 关闭软件柔和淡出
            else:
                chapter = "随软件同生共死 · 柔和退场"
                title = "随 Antigravity 启动自动唤醒 · 关闭软件优雅缩小淡出"
                sub = "后台零残留进程，支持热插拔自动增减新接入的大模型形象"
                accent = "#34D399"
                fu = clamp((t - 27.95) / 0.6)
                ease_f = fu * fu
                for c in BUDDIES_CFG:
                    opacities[c["id"]] = max(0.0, 1.0 - ease_f)
                    sc = 1.0 - 0.22 * ease_f
                    scales[c["id"]] = [sc, sc]

            if chat_attached:
                d_att = ImageDraw.Draw(frame)
                d_att.rounded_rectangle((394, 838, 578, 870), radius=9, fill=(44, 36, 78, 245), outline=(167, 139, 250, 230), width=1)
                d_att.text((408, 845), "[PDF] 设计稿.pdf · 已贴入", font=get_font(13, bold=True), fill=(233, 213, 255, 255))

            for c in BUDDIES_CFG:
                bid = c["id"]
                draw_buddy(
                    frame, avatars[bid], c, pos[bid][0], pos[bid][1], t,
                    model_text=model_override[bid], state=states[bid], opacity=opacities[bid],
                    scale_x=scales[bid][0], scale_y=scales[bid][1], angle=angles[bid],
                    enter_u=enter_us[bid], drop_ring=drop_rings[bid], emote=emotes[bid], eat_u=eat_us[bid],
                )

            for pf, pt, pu, plb in planes:
                fb = next(x for x in BUDDIES_CFG if x["id"] == pf)
                draw_paper_plane(frame, (pos[pf][0], pos[pf][1] - 20), (pos[pt][0], pos[pt][1] - 20), pu, fb["accent"], fb["secondary"], plb)

            if picker_args:
                draw_model_picker_popup(frame, *picker_args)
            if telemetry_args:
                draw_telemetry_popup(frame, *telemetry_args)
            if toast_args:
                draw_toast_or_summary(frame, *toast_args)

            if drag_file_badge:
                fx, fy, ftxt, fcol = drag_file_badge
                d_f = ImageDraw.Draw(frame)
                ff = get_font(15, bold=True)
                tb = d_f.textbbox((0, 0), ftxt, font=ff)
                d_f.rounded_rectangle((fx, fy, fx + (tb[2] - tb[0]) + 24, fy + 34), radius=9, fill=(24, 28, 42, 245), outline=hex_rgba(fcol, 240), width=2)
                d_f.text((fx + 12, fy + 6), ftxt, font=ff, fill=(248, 250, 252, 255))

            if cursor_pos:
                draw_cursor(frame, cursor_pos[0], cursor_pos[1], cursor_click)

            draw_hud_and_subtitle(frame, chapter, title, sub, accent)

        for kt, kname in keyframe_times.items():
            if kname not in saved_kf and abs(t - kt) < (0.6 / FPS):
                frame.convert("RGB").save(os.path.join(kf_dir, kname))
                saved_kf.add(kname)

        proc.stdin.write(frame.convert("RGB").tobytes())

    proc.stdin.close()
    err = proc.stderr.read().decode("utf-8", errors="replace")
    ret = proc.wait()
    elapsed = time.time() - t0_wall
    if ret != 0:
        print(f"FFMPEG_FAILED ret={ret}\n{err[-800:]}")
        sys.exit(1)
    size_mb = os.path.getsize(OUT_PATH) / (1024 * 1024)
    print(f"VIDEO_V2_OK path={OUT_PATH} frames={TOTAL_FRAMES} size_mb={size_mb:.2f} elapsed={elapsed:.1f}s keyframes={len(saved_kf)}")


if __name__ == "__main__":
    render_video()
