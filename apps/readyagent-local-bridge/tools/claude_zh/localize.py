"""Only translate literal, non-interpolated UI messages with matching English source."""
import hashlib
import json
import re
from pathlib import Path

MSG = r'(?P<msg>"(?:[^"\\\n]|\\.){1,500}")'
KEY = r'(?P<id>[A-Za-z0-9+/]{10})'
PATTERNS = [
    re.compile(r'defaultMessage:' + MSG + r',id:"' + KEY + '"'),
    re.compile(r'id:"' + KEY + r'",defaultMessage:' + MSG),
    re.compile(r'(?<=[,(])' + MSG + r',"' + KEY + r'"(?=[,)])'),
]
TRANSLATIONS = json.loads(Path(__file__).with_name("zh-Hans.json").read_bytes())


def replace(match):
    try:
        text = json.loads(match["msg"])
        key = match["id"] + ":" + hashlib.sha256(text.encode()).hexdigest()[:16]
    except (ValueError, UnicodeError):
        return match[0]
    zh = TRANSLATIONS.get(key)
    if match["id"] == "GA59gdsW94" and text == (
            "Claude is set up to run through {provider} using the configuration saved on this device."):
        zh = "Claude 将使用此设备保存的配置，通过{provider}运行。"
    elif not zh or any(c in text + zh for c in '{}<>\\\n'):
        return match[0]
    a, b = match.span("msg")
    return match[0][:a-match.start()] + json.dumps(zh) + match[0][b-match.start():]


def translate(source):
    for pattern in PATTERNS:
        source = pattern.sub(replace, source)
    return source


def localize(native, web, version):
    if json.loads((native / "package.json").read_bytes())["version"] != version:
        raise ValueError("wrong Claude version")
    i18n = native / "resources/i18n"
    en = i18n / "en-US.json"
    menu = json.loads(en.read_bytes())
    chinese = json.loads((i18n / "zh-Hans.json").read_bytes())
    updates = {k: v for k, v in chinese.items() if k in menu and v}
    if not updates:
        raise ValueError("no native translations")
    menu.update(updates)
    en.write_text(json.dumps(menu), encoding="utf8")
    changed = 0
    for path in (web / "assets").rglob("*.js"):
        raw = path.read_text(encoding="utf8")
        translated = translate(raw)
        if raw != translated:
            path.write_text(translated, encoding="utf8")
            changed += 1
    print(f"translated native keys={len(updates)}, web files={changed}", flush=True)
    if changed < 500:
        raise ValueError("UI layout changed, review translation coverage before signing")
