# SPDX-License-Identifier: GPL-3.0-only
# Dil dosyalarını (Resources/<dil>.lproj/*.strings) ve LKey'i strings_source.py'den üretir.
# Kullanım: /opt/homebrew/opt/python@3/libexec/bin/python3 -I Scripts/dev/generate_strings.py
import json, os, re, sys
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
sys.path.insert(0, os.path.dirname(__file__))
from strings_source import GROUPS, INFO_PLIST, QUICK_LOOK_INFO_PLIST, APP_SHORTCUTS, SERVICES_MENU, BROWSER_EXTENSION

HEADERS = {
    "tr": "/* Descarcator arayüz metinleri — Türkçe (varsayılan dil). Anahtarlar LKey ile birebir aynıdır. */",
    "en": "/* Descarcator interface strings — English. Keys match LKey 1:1. */",
    "ro": "/* Textele interfeței Descarcator — română. Cheile corespund 1:1 cu LKey. */",
}
INFO_HEADERS = {"tr": "/* Uygulama Info.plist metinleri */", "en": "/* App Info.plist strings */", "ro": "/* Textele Info.plist ale aplicației */"}
QUICK_LOOK_INFO_HEADERS = {"tr": "/* Hızlı Bakış eklentisinin Info.plist metinleri */", "en": "/* Quick Look extension Info.plist strings */",
                           "ro": "/* Textele Info.plist ale extensiei Privire rapidă */"}

def esc(text):
    return text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")

seen = set()
for _, rows in GROUPS:
    for key, *_ in rows:
        if key in seen: sys.exit(f"duplicate key {key}")
        seen.add(key)
for row in APP_SHORTCUTS:
    if row[0] != row[2] or any("${applicationName}" not in text for text in row[1:]):
        sys.exit(f"app shortcut phrase must be its English text and name ${{applicationName}}: {row[0]}")
    # Madde 98: parametreli cümleler (${pair}, ${connection}, ${mode}) her dilde aynı parametreleri birer kez adlandırır.
    if len({tuple(sorted(re.findall(r"\$\{[A-Za-z]+\}", text))) for text in row[1:]}) != 1:
        sys.exit(f"app shortcut phrase parameters differ between languages: {row[0]}")
# Tarayıcı eklentisi (madde 8): anahtarlar tek, yer tutucular ($AD$) her dilde aynı, ad ve açıklama Chrome'un sınırlarında.
extension_keys = [row[0] for row in BROWSER_EXTENSION]
if len(set(extension_keys)) != len(extension_keys):
    sys.exit("duplicate browser extension key")
for key, *texts, note in BROWSER_EXTENSION:
    if len({tuple(sorted(re.findall(r"\$[A-Za-z0-9_@]+\$", text))) for text in texts}) != 1:
        sys.exit(f"browser extension placeholders differ between languages: {key}")
    limit = {"extensionName": 75, "extensionDescription": 132}.get(key)
    if limit and any(len(text) > limit for text in texts):
        sys.exit(f"browser extension text longer than {limit} characters: {key}")

for index, code in enumerate(["tr", "en", "ro"]):
    lines = [HEADERS[code], ""]
    for title, rows in GROUPS:
        for row in rows:
            lines.append(f'"{row[0]}" = "{esc(row[1 + index])}";')
    path = os.path.join(ROOT, "Resources", f"{code}.lproj", "Localizable.strings")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w").write("\n".join(lines) + "\n")
    info = [INFO_HEADERS[code]] + [f'"{k}" = "{esc(v)}";' for k, v in INFO_PLIST[code]]
    open(os.path.join(ROOT, "Resources", f"{code}.lproj", "InfoPlist.strings"), "w").write("\n".join(info) + "\n")
    # Finder Hızlı Bakış eklentisinin adı (madde 123): eklenti paketinin kendi InfoPlist.strings'i.
    quick_look = os.path.join(ROOT, "Resources", "QuickLook", f"{code}.lproj", "InfoPlist.strings")
    os.makedirs(os.path.dirname(quick_look), exist_ok=True)
    lines = [QUICK_LOOK_INFO_HEADERS[code]] + [f'"{k}" = "{esc(v)}";' for k, v in QUICK_LOOK_INFO_PLIST[code]]
    open(quick_look, "w").write("\n".join(lines) + "\n")
    # Kestirme cümleleri ve Finder hizmetinin menü adı (madde 6): anahtar İngilizce metindir.
    for name, rows in (("AppShortcuts", APP_SHORTCUTS), ("ServicesMenu", SERVICES_MENU)):
        body = [f"/* {name} */"] + [f'"{esc(row[0])}" = "{esc(row[1 + index])}";' for row in rows]
        open(os.path.join(ROOT, "Resources", f"{code}.lproj", f"{name}.strings"), "w").write("\n".join(body) + "\n")
    # Chrome ve Edge eklentisinin dil dosyaları (madde 8): her dilin kendi messages.json'ı, aynı anahtarlarla.
    messages = {row[0]: {"message": row[1 + index], "description": row[4]} for row in BROWSER_EXTENSION}
    locale = os.path.join(ROOT, "BrowserExtension", "Chromium", "_locales", code, "messages.json")
    os.makedirs(os.path.dirname(locale), exist_ok=True)
    open(locale, "w", encoding="utf-8").write(json.dumps(messages, ensure_ascii=False, indent=2, sort_keys=True) + "\n")

# LKey
enum = ["/// Tüm arayüz metinlerinin anahtarları. Her anahtar tr/en/ro tablolarında birebir bulunmalıdır (testlerle denetlenir).",
        "/// Scripts/dev/generate_strings.py ile strings_source.py'den üretilir; elle değiştirmeyin.",
        "public enum LKey: String, CaseIterable, Sendable {"]
for title, rows in GROUPS:
    enum.append(f"    // {title}")
    keys = [r[0] for r in rows]
    line = "    case "
    for key in keys:
        piece = key + ", "
        if len(line) + len(piece) > 120:
            enum.append(line.rstrip(", "))
            line = "    case "
        line += piece
    enum.append(line.rstrip(", "))
enum.append("}")
# Uygulama ile Hızlı Bakış eklentisi aynı LKey'i kullanır (madde 123: ortak hedef DescarcatorShared).
loc = os.path.join(ROOT, "Sources", "DescarcatorShared", "Localization.swift")
src = open(loc).read()
start = src.index("/// Tüm arayüz metinlerinin anahtarları.")
end = src.index("}", src.index("public enum LKey")) + 1
src = src[:start] + "\n".join(enum) + src[end:]
open(loc, "w").write(src)
print(f"{len(seen)} keys")
