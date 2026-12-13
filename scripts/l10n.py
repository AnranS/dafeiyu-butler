#!/usr/bin/env python3
"""界面文字的中英文维护工具（大肥鱼管家）。

代码里直接写中文：SwiftUI 的 Text("中文") 等由系统自动本地化，其他地方用 L("中文")；
会被保存下来的文字用 LKey("中文") 标记、显示时 L10n.lookup。英文翻译在
Resources/Localization/en.lproj/Localizable.strings，以中文原文为 key。

    python3 scripts/l10n.py check            # 检查：漏翻、过期的翻译、占位符不一致、忘了包 L() 的中文
    python3 scripts/l10n.py missing > t.json # 导出还没有英文的 key（{"中文": ""}），翻译后：
    python3 scripts/l10n.py merge t.json     # 校验并合并进 Localizable.strings（--prune 顺便删掉不再使用的）

不需要翻译的中文字面量（搜索关键词、保存下来的数据、调试代码）在同一行或上一行写 `l10n:keep`。
"""
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCES = ROOT / 'Sources'
STRINGS = ROOT / 'Resources/Localization/en.lproj/Localizable.strings'
CJK = re.compile(r'[\u4e00-\u9fff\u3000-\u303f\uff00-\uffef]')
SPEC = re.compile(r'%(?:(\d+)\$)?([-+ #0]*\d*(?:\.\d+)?(?:ll|l|h)?[@dDuUxXoOfeEgGcCsSpaA])|%%')
SKIP_FILES = {'DebugRender.swift', 'LauncherSelfTest.swift'}
DATA_CALLS = ('.hasPrefix(', '.hasSuffix(', '.contains(', '.starts(with:', 'range(of:', 'firstRange(of:',
              'components(separatedBy:', 'replacingOccurrences(of:', '.firstIndex(of:', '.trimmingPrefix(',
              'split(separator:', '.removeAll(where:')


# MARK: - Swift 字符串字面量扫描（含插值里嵌套的字面量）

class Lit:
    def __init__(self, start, line, col):
        self.start, self.end, self.line, self.col = start, None, line, col
        self.parts = []          # ('text', str) / ('interp', None)
        self.children = []
        self.enclosing = None    # 外层最近的括号：('[', 位置)

    def has_cjk(self):
        return any(k == 'text' and CJK.search(v) for k, v in self.parts)

    def key(self):
        """和 L10nKey 一致：没有插值时是原文；有插值时字面部分的 % 写成 %%，插值写成 %@"""
        if not any(k == 'interp' for k, _ in self.parts):
            return ''.join(v for _, v in self.parts)
        return ''.join(v.replace('%', '%%') if k == 'text' else '%@' for k, v in self.parts)


ESC = {'n': '\n', 't': '\t', 'r': '\r', '0': '\0', '\\': '\\', '"': '"', "'": "'"}


def scan(src):
    n = len(src)
    line_starts = [0] + [i + 1 for i, ch in enumerate(src) if ch == '\n']
    import bisect

    def pos(i):
        ln = bisect.bisect_right(line_starts, i) - 1
        return ln + 1, len(src[line_starts[ln]:i].encode('utf-8')) + 1

    top, sinks = [], []

    def code(i, stop_at_paren):
        depth, stack = 0, []
        while i < n:
            c = src[i]
            if src.startswith('//', i):
                j = src.find('\n', i)
                i = n if j < 0 else j
                continue
            if src.startswith('/*', i):
                d = 0
                while i < n:
                    if src.startswith('/*', i):
                        d += 1; i += 2
                    elif src.startswith('*/', i):
                        d -= 1; i += 2
                    else:
                        i += 1
                    if d == 0:
                        break
                continue
            if c == '"' or (c == '#' and re.match(r'#+"', src[i:i + 8])):
                lit, i = string(i)
                lit.enclosing = stack[-1] if stack else None
                (sinks[-1] if sinks else top).append(lit)
                continue
            if c in '([{':
                if c == '(':
                    depth += 1
                stack.append((c, i))
            elif c in ')]}':
                if c == ')':
                    if stop_at_paren and depth == 0:
                        return i
                    depth -= 1
                if stack:
                    stack.pop()
            i += 1
        return i

    def string(i):
        start, hashes = i, 0
        while src[i] == '#':
            hashes += 1; i += 1
        multi = src.startswith('"""', i)
        q = '"""' if multi else '"'
        i += len(q)
        lit = Lit(start, *pos(start))
        close, esc, buf = q + '#' * hashes, '\\' + '#' * hashes, []
        while i < n:
            if src.startswith(close, i):
                i += len(close)
                break
            if src.startswith(esc, i):
                j = i + len(esc)
                e = src[j]
                if e == '(':
                    if buf:
                        lit.parts.append(('text', ''.join(buf))); buf = []
                    sinks.append(lit.children)
                    k = code(j + 1, True)
                    sinks.pop()
                    lit.parts.append(('interp', None))
                    i = k + 1
                    continue
                if e == 'u' and src[j + 1] == '{':
                    k = src.index('}', j)
                    buf.append(chr(int(src[j + 2:k], 16))); i = k + 1
                    continue
                if multi and e == '\n':
                    i = j + 1
                    continue
                buf.append(ESC.get(e, e)); i = j + 1
                continue
            buf.append(src[i]); i += 1
        if buf:
            lit.parts.append(('text', ''.join(buf)))
        lit.end = i
        if multi:
            dedent(lit, hashes)
        return lit, i

    def dedent(lit, hashes):
        body_end = lit.end - 3 - hashes
        indent = src[src.rfind('\n', 0, body_end) + 1:body_end]
        out = []
        for idx, (k, v) in enumerate(lit.parts):
            if k == 'text':
                if idx == 0 and v.startswith('\n'):
                    v = v[1:]
                if indent:
                    v = v.replace('\n' + indent, '\n')
                    if idx == 0 and v.startswith(indent):
                        v = v[len(indent):]
                if idx == len(lit.parts) - 1:
                    v = v[:-(len(indent) + 1)] if v.endswith('\n' + indent) else v[:-1] if v.endswith('\n') else v
            out.append((k, v))
        lit.parts = out

    code(0, False)
    return top


def walk(lits):
    for lit in lits:
        yield lit
        yield from walk(lit.children)


# MARK: - 收集 key

def swiftui_keys():
    """用编译器提取 SwiftUI 自动本地化的字面量：{(文件, 行, 列): key}"""
    out = {}
    with tempfile.TemporaryDirectory() as tmp:
        for product in ('DafeiyuApp', 'dafeiyu'):
            r = subprocess.run(['swift', 'build', '--product', product, '-Xswiftc', '-emit-localized-strings',
                                '-Xswiftc', '-emit-localized-strings-path', '-Xswiftc', tmp],
                               cwd=ROOT, capture_output=True, text=True)
            if r.returncode != 0:
                sys.exit(r.stdout[-3000:] + r.stderr[-3000:])
        for f in pathlib.Path(tmp).glob('*.stringsdata'):
            d = json.loads(f.read_text())
            for entries in d.get('tables', {}).values():
                for e in entries:
                    loc = e.get('location', {})
                    out[(os.path.realpath(d['source']), loc.get('startingLine'), loc.get('startingColumn'))] = e['key']
    return out


def collect():
    """返回 (要翻译的 key → 第一次出现的位置, 忘了包 L() 的中文字面量列表)"""
    sw = swiftui_keys()
    keys, lint = {}, []
    for (path, line, _), k in sw.items():
        if CJK.search(k):
            keys.setdefault(k, f'{pathlib.Path(path).name}:{line}')
    for f in sorted(SOURCES.glob('**/*.swift')):
        if f.name in SKIP_FILES:
            continue
        src = f.read_text()
        lines = src.split('\n')
        real = os.path.realpath(f)
        for lit in walk(scan(src)):
            if not lit.has_cjk():
                continue
            if (real, lit.line, lit.col) in sw:
                continue
            ls = src.rfind('\n', 0, lit.start) + 1
            le = src.find('\n', lit.end)
            before, after = src[ls:lit.start].rstrip(), src[lit.end:le if le >= 0 else len(src)].lstrip()
            line_text = lines[lit.line - 1]
            where = f'{f.relative_to(ROOT)}:{lit.line}'
            if re.search(r'\b(L|LKey|WL)\($', before):
                keys.setdefault(lit.key(), where)
                continue
            if re.match(r'^\s*(?:(?:public|private|fileprivate|internal|indirect)\s+)*case\b', line_text):
                if before.endswith('='):           # 枚举原始值：显示时用 L10n.lookup(rawValue)
                    keys.setdefault(lit.key(), where)
                    continue
                if re.match(r'^\s*case\s*$', src[ls:lit.start]) or re.match(r'^\s*case\b[^:]*,\s*$', src[ls:lit.start]):
                    continue                        # switch 的匹配模式
            if 'l10n:keep' in line_text or (lit.line > 1 and 'l10n:keep' in lines[lit.line - 2]):
                continue
            if re.search(r'(==|!=|~=)$', before) or re.match(r'^(==|!=)', after):
                continue
            if any(before.endswith(c) for c in DATA_CALLS):
                continue
            if lit.enclosing and lit.enclosing[0] == '[' and after.startswith(':') and not before.endswith('?'):
                continue                            # 字典的 key
            if before.endswith('verbatim:'):
                continue
            lint.append(f'{where}: {lit.key()[:60]!r}')
    return keys, lint


# MARK: - Localizable.strings

def read_strings():
    if not STRINGS.exists():
        return {}
    r = subprocess.run(['plutil', '-convert', 'json', '-o', '-', str(STRINGS)], capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit(f'{STRINGS} 格式错误：{r.stderr}')
    return json.loads(r.stdout)


def esc(s):
    return s.replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n').replace('\t', '\\t')


def write_strings(table):
    head = ('/* 大肥鱼管家 / Dafeiyu — English UI text. Key = the Simplified Chinese source text.\n'
            '   Keep placeholders (%@, %lld, %.1f, %%) — reorder with %1$@ %2$@. Maintained with scripts/l10n.py. */\n\n')
    body = ''.join(f'"{esc(k)}" = "{esc(v)}";\n' for k, v in sorted(table.items()))
    STRINGS.parent.mkdir(parents=True, exist_ok=True)
    STRINGS.write_text(head + body)
    r = subprocess.run(['plutil', '-lint', str(STRINGS)], capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit(r.stdout + r.stderr)


def spec_problem(key, val):
    def parse(s):
        types, numbered, pct = [], [], 0
        for m in SPEC.finditer(s):
            if m.group(0) == '%%':
                pct += 1
            elif m.group(1):
                numbered.append((int(m.group(1)), m.group(2)))
            else:
                types.append(m.group(2))
        if numbered and types:
            return None, pct
        return (types or [t for _, t in sorted(numbered)]), pct
    kt, kp = parse(key)
    vt, vp = parse(val)
    if vt is None:
        return 'mixes %1$@ and %@'
    if kt != vt:
        return f'placeholders {vt} != {kt}'
    if kp != vp:
        return f'"%%" count {vp} != {kp}'
    if not kt and key.count('%') != val.count('%'):
        return '"%" count differs'
    return None


# MARK: - 命令

def main(argv):
    cmd = argv[1] if len(argv) > 1 else 'check'
    if cmd == 'check':
        keys, lint = collect()
        table = read_strings()
        missing = [k for k in keys if k not in table]
        stale = [k for k in table if k not in keys]
        bad = [(k, p) for k, v in table.items() if (p := spec_problem(k, v))]
        for k in missing:
            print(f'missing translation  {keys[k]}: {k[:60]!r}')
        for k in stale:
            print(f'unused translation   {k[:60]!r}')
        for k, p in bad:
            print(f'bad placeholders     {k[:60]!r}: {p}')
        for x in lint:
            print(f'not localized        {x}   (wrap in L(…), or mark l10n:keep)')
        print(f'{len(keys)} keys, {len(table)} translations: {len(missing)} missing, {len(stale)} unused, '
              f'{len(bad)} bad placeholders, {len(lint)} unwrapped literals')
        return 1 if missing or bad or lint else 0
    if cmd == 'missing':
        keys, _ = collect()
        table = read_strings()
        json.dump({k: '' for k in keys if k not in table}, sys.stdout, ensure_ascii=False, indent=1)
        print()
        return 0
    if cmd == 'merge':
        new = json.load(open(argv[2]))
        table = read_strings()
        errors = [f'{k[:60]!r}: {p}' for k, v in new.items() if v and (p := spec_problem(k, v))]
        if errors:
            print('\n'.join(errors))
            return 1
        table.update({k: v for k, v in new.items() if v})
        if '--prune' in argv:
            keys, _ = collect()
            table = {k: v for k, v in table.items() if k in keys}
        write_strings(table)
        print(f'{STRINGS.relative_to(ROOT)}: {len(table)} translations')
        return 0
    print(__doc__)
    return 2


if __name__ == '__main__':
    sys.exit(main(sys.argv))
