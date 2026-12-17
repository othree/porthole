#!/usr/bin/env python3
"""Checks the translations against the text the code uses.

    python3 Scripts/l10n.py check          missing, unused and mismatched translations; exits 1 on any
    python3 Scripts/l10n.py keys           every key the code uses, one JSON string per line
    python3 Scripts/l10n.py write LANG F   rewrites Resources/LANG.lproj/Localizable.strings from the
                                           JSON object in F (key -> translation), in source order

Keys are the Traditional Chinese text inside L("...") and LFormat("...") calls in Sources/.
"""
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
LANGUAGES = ['en', 'ja']


# --- Reading L("...") from Swift ------------------------------------------------------------

def scan_string(src, i):
    """src[i] opens a literal. Returns (end, triple, parts): ('text', raw) and ('expr', code)."""
    triple = src.startswith('"""', i)
    j = i + (3 if triple else 1)
    parts, buf = [], ''
    while True:
        if triple and src.startswith('"""', j):
            parts.append(('text', buf))
            return j + 3, triple, parts
        c = src[j]
        if not triple and c == '"':
            parts.append(('text', buf))
            return j + 1, triple, parts
        if c == '\\':
            if src[j + 1] == '(':
                parts.append(('text', buf))
                buf = ''
                k, depth, start = j + 2, 1, j + 2
                while depth:
                    ch = src[k]
                    if ch == '"':
                        k, _, _ = scan_string(src, k)
                        continue
                    depth += {'(': 1, ')': -1}.get(ch, 0)
                    k += 1
                parts.append(('expr', src[start:k - 1]))
                j = k
                continue
            buf += src[j:j + 2]
            j += 2
            continue
        buf += c
        j += 1


def unescape(raw):
    out, i = '', 0
    while i < len(raw):
        c = raw[i]
        if c != '\\':
            out += c
            i += 1
            continue
        n = raw[i + 1]
        if n == 'u':
            end = raw.index('}', i)
            out += chr(int(raw[i + 3:end], 16))
            i = end + 1
            continue
        out += {'n': '\n', 't': '\t', '\n': ''}.get(n, n)
        i += 2
    return out


def dedent(value):
    lines = value.split('\n')
    indent = lines[-1]
    body = [l[len(indent):] if l.startswith(indent) else l.lstrip() for l in lines[1:-1]]
    return '\n'.join(body)


def keys_in_sources():
    keys = {}
    for path in sorted((ROOT / 'Sources').rglob('*.swift')):
        src = path.read_text(encoding='utf-8')
        for m in re.finditer(r'\bL(?:Format)?\("', src):
            end, triple, parts = scan_string(src, m.end() - 1)
            raw = ''.join(p[1] if p[0] == 'text' else '%@' for p in parts)
            value = dedent(unescape(raw)) if triple else unescape(raw)
            line = src.count('\n', 0, m.start()) + 1
            keys.setdefault(value, f'{path.relative_to(ROOT)}:{line}')
    return keys


# --- .strings files --------------------------------------------------------------------------

def quote(text):
    return '"' + text.replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n') + '"'


def read_strings(path):
    if not path.exists():
        return {}
    text = path.read_text(encoding='utf-8')
    pattern = re.compile(r'"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;')
    return {unescape(k): unescape(v) for k, v in pattern.findall(text)}


def write_strings(path, translations, keys):
    lines = ['/* Porthole. Keys are the Traditional Chinese text in L("...") calls; see DEVELOPMENT.md. */', '']
    for key, where in keys.items():
        if key in translations:
            lines.append(f'/* {where} */')
            lines.append(f'{quote(key)} = {quote(translations[key])};')
            lines.append('')
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text('\n'.join(lines), encoding='utf-8')


SPEC = r'%(?:\d+\$)?[-+ #0]*\d*(?:\.\d+)?[@dfiuxXeEgGcs]'


def lone_percent(text):
    """A % that is neither %% nor a format: String(format:) would misread it."""
    return '%' in re.sub(SPEC, '', text.replace('%%', ''))


def arguments(text):
    """How many arguments a format takes, ignoring %%."""
    spec = r'%(?:(\d+)\$)?[-+ #0]*\d*(?:\.\d+)?([@dfiuxXeEgGcs])'
    found = re.findall(spec, text.replace('%%', ''))
    numbered = {int(n) for n, _ in found if n}
    return max(numbered) if numbered else len(found)


# --- Commands --------------------------------------------------------------------------------

def check():
    keys = keys_in_sources()
    problems = 0
    for lang in LANGUAGES:
        translations = read_strings(ROOT / 'Resources' / f'{lang}.lproj' / 'Localizable.strings')
        for key, where in keys.items():
            if key not in translations:
                print(f'{lang}: missing  {where}  {key!r}')
                problems += 1
            elif lone_percent(translations[key]) or lone_percent(key):
                print(f'{lang}: lone % (write %% for a percent sign)  {where}  {key!r} -> {translations[key]!r}')
                problems += 1
            elif arguments(key) != arguments(translations[key]):
                print(f'{lang}: arguments differ  {where}  {key!r} -> {translations[key]!r}')
                problems += 1
        for key in translations.keys() - keys.keys():
            print(f'{lang}: unused  {key!r}')
            problems += 1
    print(f'{len(keys)} keys, {problems} problems')
    return 1 if problems else 0


def main():
    command = sys.argv[1] if len(sys.argv) > 1 else 'check'
    if command == 'check':
        sys.exit(check())
    if command == 'keys':
        for key in keys_in_sources():
            print(json.dumps(key, ensure_ascii=False))
        return
    if command == 'write':
        lang, source = sys.argv[2], sys.argv[3]
        translations = json.loads(pathlib.Path(source).read_text(encoding='utf-8'))
        write_strings(ROOT / 'Resources' / f'{lang}.lproj' / 'Localizable.strings', translations, keys_in_sources())
        return
    sys.exit(__doc__)


main()
