# -*- coding: utf-8 -*-
"""Asksis Page JSON: белый список блоков и действий (тот же формат, что в axis/apps/asksis_pages.lua)."""
ACTIONS = {"navigate", "play_video", "play_audio", "save_txt", "bookmark", "copy", "open_app", "game_jump", "retry"}
INPUT_ACTIONS = ACTIONS | {"weather_city", "youtube_code", "tools_calc", "tools_hex", "tools_note", "tools_json",
                           "radio_add", "rednet_go", "settings_backend", "settings_city", "wiki_q", "bookmarks_q", "history_q"}
BLOCK_TYPES = {"heading", "text", "quote", "code", "list", "link", "button", "input", "row", "color_swatch", "hr", "kv"}


def clean_str(value, limit=4000):
    if value is None:
        return ""
    s = str(value)
    s = "".join(ch if (ch >= " " or ch in "\n\t") else " " for ch in s)
    return s[:limit]


def heading(text, level=2):
    level = max(1, min(3, int(level or 2)))
    return {"type": "heading", "level": level, "text": clean_str(text, 200)}


def text_block(text, muted=False, bold=False):
    return {"type": "text", "text": clean_str(text, 8000), "muted": bool(muted), "bold": bool(bold)}


def quote(text):
    return {"type": "quote", "text": clean_str(text, 4000)}


def code_block(text):
    return {"type": "code", "text": clean_str(text, 8000)}


def list_block(items, ordered=False):
    out = [clean_str(x, 400) for x in (items or []) if clean_str(x, 400)]
    return {"type": "list", "items": out[:40], "ordered": bool(ordered)}


def link_block(label, url, desc=""):
    return {"type": "link", "label": clean_str(label or url, 160), "url": clean_str(url, 600), "desc": clean_str(desc, 400)}


def button_block(label, action, arg="", style=None):
    if action not in ACTIONS:
        action = "navigate"
    b = {"type": "button", "label": clean_str(label or action, 80), "action": action, "arg": clean_str(arg, 600)}
    if style:
        b["style"] = clean_str(style, 16)
    return b


def row_block(items):
    out = []
    for it in items or []:
        if not isinstance(it, dict):
            continue
        if "url" in it and "action" not in it:
            out.append(link_block(it.get("label"), it.get("url"), it.get("desc", "")))
        else:
            act = it.get("action", "navigate")
            if act not in ACTIONS:
                act = "navigate"
            out.append(button_block(it.get("label"), act, it.get("arg", it.get("url", ""))))
        if len(out) >= 12:
            break
    return {"type": "row", "items": out}


def kv_block(items):
    out = []
    for it in items or []:
        if isinstance(it, dict):
            k = clean_str(it.get("k", it.get("key", "")), 80)
            v = clean_str(it.get("v", it.get("value", "")), 800)
        elif isinstance(it, (list, tuple)) and len(it) >= 2:
            k, v = clean_str(it[0], 80), clean_str(it[1], 800)
        else:
            continue
        if k:
            out.append({"k": k, "v": v})
        if len(out) >= 30:
            break
    return {"type": "kv", "items": out}


def hr_block():
    return {"type": "hr"}


def color_swatch(hex_color, label=""):
    h = str(hex_color or "").strip().lstrip("#")
    if len(h) != 6:
        h = "FF5000"
    return {"type": "color_swatch", "hex": "#" + h.upper(), "label": clean_str(label, 80)}


def normalize_block(b):
    if not isinstance(b, dict):
        return None
    t = str(b.get("type", ""))
    if t not in BLOCK_TYPES:
        return None
    if t == "heading":
        return heading(b.get("text", ""), b.get("level", 2))
    if t == "text":
        return text_block(b.get("text", ""), b.get("muted", False), b.get("bold", False))
    if t == "quote":
        return quote(b.get("text", ""))
    if t == "code":
        return code_block(b.get("text", ""))
    if t == "list":
        return list_block(b.get("items", []), b.get("ordered", False))
    if t == "link":
        return link_block(b.get("label"), b.get("url"), b.get("desc", ""))
    if t == "button":
        return button_block(b.get("label"), b.get("action", "navigate"), b.get("arg", b.get("url", "")))
    if t == "row":
        return row_block(b.get("items", []))
    if t == "kv":
        return kv_block(b.get("items", []))
    if t == "color_swatch":
        return color_swatch(b.get("hex"), b.get("label", ""))
    if t == "hr":
        return hr_block()
    if t == "input":
        sa = b.get("submitAction", "navigate")
        if sa not in INPUT_ACTIONS:
            sa = "navigate"
        return {"type": "input", "id": clean_str(b.get("id", ""), 40), "placeholder": clean_str(b.get("placeholder", ""), 120),
                "value": clean_str(b.get("value", ""), 500), "submitAction": sa}
    return None


def make_page(title, url="", source="reader", blocks=None):
    out_blocks = []
    for b in blocks or []:
        nb = normalize_block(b)
        if nb:
            out_blocks.append(nb)
        if len(out_blocks) >= 120:
            break
    return {
        "title": clean_str(title or "Asksis", 160) or "Asksis",
        "url": clean_str(url, 600),
        "source": clean_str(source, 20) or "reader",
        "blocks": out_blocks,
    }
