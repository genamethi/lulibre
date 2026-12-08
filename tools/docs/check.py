#!/usr/bin/env python3
"""Check generated API coverage and local HTML links using only the stdlib."""
from html.parser import HTMLParser
import os
from pathlib import Path
import re
import sys
from urllib.parse import unquote, urlsplit


class Page(HTMLParser):
    def __init__(self, path):
        super().__init__(convert_charrefs=True)
        self.ids, self.links, self.tags, self.text = set(), [], set(), []
        self.feed(path.read_text())

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        self.tags.add(tag)
        self.ids.update(attrs[k] for k in ("id", "name") if k in attrs)
        if "href" in attrs:
            self.links.append(attrs["href"])

    def handle_data(self, data):
        self.text.append(data)


# These sources register Lua-visible native functions. expr.core is internal;
# expr exposes its functions with documented names. Object methods use p:/t:.
NATIVE = {
    "l_setman.c": "setman.", "l_evman.c": "evman.",
    "l_scrn.c": "scrnman.", "l_db.c": "bookman.",
    "l_library.c": "store.", "l_mesr.c": "mesr.",
    "l_curl.c": "curl.", "l_job.c": "taskman.",
    "l_proc.c": "utils.", "l_match.c": "expr.",
    "l_txt.c": "txt.", "l_panel.c": "p:",
}


def registered(text):
    for table in re.findall(r'(?:static\s+)?const luaL_Reg \w+\[\]\s*=\s*\{(.*?)\n?\s*\};', text, re.S):
        yield from re.findall(r'\{\s*"([^"\n]+)"\s*,', table)


def coverage(output):
    errors = []
    listed = re.findall(r'"(lua/[^"\n]+\.lua)"', Path("config.ld").read_text())
    inventory = Path("docs/api-coverage.md").read_text()
    expected = set(re.findall(r"\(reference/library/([\w.]+)\.html\)", inventory))
    if len(listed) != len(set(listed)):
        errors.append("config.ld lists duplicate Lua sources")
    modules = set()
    for name in listed:
        source = Path(name)
        if not source.is_file():
            errors.append(f"{name}: configured source is missing")
            continue
        text = source.read_text()
        module = re.search(r'@(?:library|submodule) ([\w.]+)', text)
        if not module:
            errors.append(f"{name}: missing module classification")
            continue
        modules.add(module[1])
        path = output / "library" / (module[1] + ".html")
        if not path.is_file():
            errors.append(f"{name}: missing generated module {path}")
            continue
        page = Page(path)
        for prefix, member in re.findall(r'^function (M|Iter|uiman)([.:][\w.]+)\(', text, re.M):
            anchor = member[1:] if prefix == "M" else prefix + member
            if anchor not in page.ids:
                errors.append(f"{name}: exported function missing from reference: {anchor}")
        for member in re.findall(r'^M\.([\w]+)\s*=', text, re.M):
            if member not in page.ids:
                errors.append(f"{name}: exported alias or field missing from reference: {member}")
        comments = "\n".join(line for line in text.splitlines() if line.startswith("---") or line.startswith("-- "))
        if re.search(r'\bdesign\b', comments, re.I):
            errors.append(f"{name}: internal reference in documentation comments")
    if modules != expected:
        errors.append(f"public module inventory: missing {sorted(expected - modules)}, unlisted {sorted(modules - expected)}")
    generated = {p.stem for p in (output / "library").glob("*.html")}
    if generated - expected:
        errors.append(f"unexpected generated modules: {sorted(generated - expected)}")
    if not (output / "index.html").is_file():
        errors.append("missing generated index")
    else:
        index = Page(output / "index.html")
        wit = output / "library" / "wit.html"
        if wit.is_file() and "code" not in Page(wit).tags:
            errors.append("Markdown did not render code spans")
        for module in modules:
            if f"library/{module}.html" not in index.links:
                errors.append(f"module unreachable from index: {module}")
    docs = "\n".join(p.read_text() for p in Path("docs").glob("*.md"))
    api = Path("docs/api.md").read_text()
    for filename, prefix in NATIVE.items():
        text = Path("src/lua", filename).read_text()
        for member in registered(text):
            if member.startswith("__"):
                continue
            symbol = prefix + member
            if filename == "l_txt.c" and member in {"line", "at", "largest", "height"}:
                symbol = "t:" + member
            if symbol not in api:
                errors.append(f"native API missing from docs/api.md: {symbol}")
    ui = Path("src/lua/l_ui.c").read_text()
    for start, end, prefix in [("int luaopen_keymap", "int luaopen_cmdman", "keymap."),
                               ("int luaopen_cmdman", "void l_ui_open", "cmdman."),
                               ("void l_ui_open", None, "uiman.")]:
        section = ui.split(start, 1)[1]
        if end:
            section = section.split(end, 1)[0]
        for member in registered(section):
            if prefix + member not in api:
                errors.append(f"native API missing from docs/api.md: {prefix}{member}")
    state = Path("src/lua/lstate.c").read_text()
    names = re.findall(r'luaL_requiref\(L, "([^"\n]+)"', state)
    names += re.findall(r'lua_setglobal\(L, "([^"\n]+)"', state)
    preload = state.split("LUA_PRELOAD_TABLE", 1)[1].split("lua_pop(L, 1)", 1)[0]
    names += re.findall(r'lua_setfield\(L, -2, "([^"\n]+)"', preload)
    for name in names:
        if name == "expr.core":  # native implementation of the expr module
            continue
        if f"`{name}`" not in inventory:
            errors.append(f"registered native/global absent from inventory: {name}")
    events = re.findall(r'\[EV_\w+\]\s*=\s*"(\w+)"', Path("src/lua/l_evman.c").read_text())
    for name in events:
        if f"| `{name}` |" not in api:
            errors.append(f"event absent from reference: {name}")
    settings = re.findall(r'\[S_\w+\]\s*=\s*\{\s*"([^"\n]+)"', Path("src/core/setdefs.c").read_text())
    for path in Path("lua").rglob("*.lua"):
        settings += re.findall(r'setman.create\("([^"\n]+)"', path.read_text())
    for name in settings:
        if f"`{name}`" not in docs:
            errors.append(f"setting absent from guides: {name}")
    commands = []
    for path in Path("src").rglob("*.c"):
        commands += re.findall(r'command_register\("([^"\n]+)"', path.read_text())
    commands += re.findall(r'cmdman.create\("([^"\n]+)"', "\n".join(p.read_text() for p in Path("lua").rglob("*.lua")))
    for name in set(commands):
        if not re.search(r'(?<![\w-])' + re.escape(name) + r'(?![\w-])', docs):
            errors.append(f"command absent from guides: {name}")
    return errors, len(listed), len(modules)


def links(root):
    root = root.resolve()
    pages = {p.resolve(): Page(p) for p in root.rglob("*.html")}
    errors = []
    for path, page in pages.items():
        if re.search(r'\bdesign\s*(?:document|\d)', " ".join(page.text), re.I):
            errors.append(f"internal reference in rendered page: {path.relative_to(root)}")
        for href in page.links:
            url = urlsplit(href)
            if url.scheme or url.netloc:
                continue
            target = ((root / unquote(url.path).lstrip("/")) if url.path.startswith("/") else path.parent / unquote(url.path)).resolve() if url.path else path
            if target.is_dir():
                target /= "index.html"
            if not target.is_relative_to(root) or not target.is_file():
                errors.append(f"{path.relative_to(root)}: broken link {href}")
            elif url.fragment and target in pages and unquote(url.fragment) not in pages[target].ids:
                errors.append(f"{path.relative_to(root)}: missing anchor {href}")
    if not pages:
        errors.append(f"no HTML pages in {root}")
    return errors, len(pages)


def main():
    if sys.argv[1:2] == ["--site"]:
        errors, count = links(Path(sys.argv[2] if len(sys.argv) > 2 else "site"))
        message = f"checked links in {count} site pages"
    else:
        output = Path(os.environ.get("DOC_OUTPUT", "build/api"))
        errors, sources, modules = coverage(output)
        # Embedded manual links resolve only after Zensical builds the site.
        if os.environ.get("DOC_SITE") != "1":
            more, count = links(output)
            errors += more
        message = f"checked {sources} public Lua sources, {modules} modules, native APIs, events, settings and commands"
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print(message)
    return 0


if __name__ == "__main__":
    sys.exit(main())
