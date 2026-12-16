#!/usr/bin/env bats
# shellcheck disable=SC2030,SC2031  # check_page and run_copy_click call bats `run` for the caller

# The project page in docs/ is static HTML: these cases keep its commands equal
# to the README, its local links resolving and its assets self-hosted.

setup_file() {
    PROJECT_ROOT="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"
    export PROJECT_ROOT
}

# Run the Python check read from stdin against the parsed page. The check sees
# `tags` (name, attributes), `text` (all text), `blocks` (one string per <code>
# inside <pre>), `page` (the file's source) and `docs` (the folder).
check_page() {
    local program
    program=$(cat)
    run python3 - "$PROJECT_ROOT" "$program" << 'PY'
import html.parser, pathlib, sys

root = pathlib.Path(sys.argv[1])
docs = root / "docs"
page = (docs / "index.html").read_text()


class Page(html.parser.HTMLParser):
    def __init__(self):
        super().__init__()
        self.tags, self.text, self.blocks, self.pre, self.code = [], [], [], 0, False

    def handle_starttag(self, tag, attrs):
        self.tags.append((tag, dict(attrs)))
        if tag == "pre":
            self.pre += 1
        elif tag == "code" and self.pre:
            self.code = True
            self.blocks.append("")

    def handle_endtag(self, tag):
        if tag == "pre":
            self.pre -= 1
        elif tag == "code":
            self.code = False

    def handle_data(self, data):
        self.text.append(data)
        if self.code:
            self.blocks[-1] += data


parsed = Page()
parsed.feed(page)
exec(sys.argv[2], {
    "tags": parsed.tags, "text": " ".join(" ".join(parsed.text).split()),
    "blocks": parsed.blocks, "page": page, "docs": docs, "root": root,
})
PY
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "website has the hero, install, features and safety sections and the fork notice" {
    check_page << 'PY'
ids = {a.get("id") for _, a in tags}
assert {"top", "install", "features", "safety"} <= ids, ids
assert sum(1 for t, _ in tags if t == "h1") == 1, "exactly one h1"
for needed in ("GPL-3.0", "modified fork of Mole", "not affiliated"):
    assert needed in text, needed
PY
}

@test "website commands are lines of the README" {
    check_page << 'PY'
readme = {line.split("#")[0].strip() for line in (root / "README.md").read_text().splitlines()}
commands = [line.strip() for block in blocks for line in block.splitlines() if line.strip()]
assert "curl -fsSL https://raw.githubusercontent.com/lnardev/raccoon/main/raccoon-install.sh | bash" in commands, commands
assert "npm install -g raccoon-sweep" in commands, commands
assert "ra clean --dry-run" in commands, commands
unknown = [c for c in commands if c not in readme]
assert not unknown, unknown
PY
}

@test "website states the macOS requirement and how deletion behaves" {
    check_page << 'PY'
for needed in ("macOS 12 or newer", "--dry-run", "Trash", "permanently"):
    assert needed in text, needed
PY
}

@test "website local links, anchors and images resolve under any base path" {
    check_page << 'PY'
ids = {a.get("id") for _, a in tags}
for tag, attrs in tags:
    if tag == "img":
        assert "alt" in attrs, attrs
    for key in ("href", "src"):
        value = attrs.get(key)
        if value is None or value.startswith("https://"):
            continue
        if value.startswith("#"):
            assert value[1:] in ids, value
        else:
            assert not value.startswith(("/", "http:")), value
            assert (docs / value).is_file(), value
PY
}

@test "website loads nothing from another host" {
    check_page << 'PY'
import re
for tag, attrs in tags:
    if tag in ("img", "script", "source", "iframe", "video", "audio"):
        assert not attrs.get("src", "").startswith(("http", "//")), attrs
    if tag == "link":
        assert not attrs.get("href", "").startswith(("http", "//")), attrs
for sheet in [page] + [p.read_text() for p in docs.glob("assets/*.css")]:
    assert not re.search(r"@import|url\(\s*['\"]?(https?:)?//", sheet), "remote asset in a stylesheet"
PY
}

@test "website declares its language, title, description and viewport" {
    check_page << 'PY'
assert any(t == "html" and a.get("lang") == "en" for t, a in tags)
assert any(t == "title" for t, _ in tags)
metas = {a.get("name"): a.get("content") for t, a in tags if t == "meta"}
assert metas.get("description"), metas
assert "width=device-width" in metas.get("viewport", ""), metas
PY
}

@test "website offers one copy button per command block, hidden without JavaScript" {
    check_page << 'PY'
buttons = [a for t, a in tags if t == "button" and "copy" in a.get("class", "").split()]
assert len(buttons) == len(blocks), (len(buttons), len(blocks))
for button in buttons:
    assert "hidden" in button and button.get("type") == "button", button
assert any(t == "script" and a.get("src") == "assets/site.js" and "defer" in a for t, a in tags)
PY
}

@test "website styles respect reduced motion, keyboard focus and narrow screens" {
    check_page << 'PY'
import re
assert any(t == "link" and a.get("href") == "assets/site.css" for t, a in tags)
sheet = (docs / "assets/site.css").read_text()
assert "prefers-reduced-motion: reduce" in sheet
assert ":focus-visible" in sheet
rules = [body for selector, body in re.findall(r"([^{}]+)\{([^{}]*)\}", sheet) if selector.strip() == "pre"]
assert any("overflow-x: auto" in body for body in rules), rules
assert ".copy[hidden]" in sheet, "a class display rule must not reveal a hidden button"
PY
}

# Run docs/assets/site.js against a one-block page. $1 is the clipboard the
# browser offers, as a JavaScript expression.
run_copy_click() {
    command -v node > /dev/null 2>&1 || skip "node is not installed"
    run node - "$PROJECT_ROOT/docs/assets/site.js" "$1" << 'JS'
const fs = require("fs");
const [script, clipboard] = process.argv.slice(2);
const code = { textContent: "ra clean --dry-run\n" };
let click;
const button = {
    hidden: true,
    textContent: "Copy",
    addEventListener: (_, handler) => { click = handler; },
    closest: () => ({ querySelector: () => code }),
};
const written = [];
const document = { querySelectorAll: () => [button] };
const navigator = { clipboard: eval(clipboard) };
new Function("document", "navigator", "setTimeout", fs.readFileSync(script, "utf8"))(document, navigator, () => {});
Promise.resolve(click()).then(() => console.log(JSON.stringify({ hidden: button.hidden, label: button.textContent, written })));
JS
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "website copy button writes the command without its trailing newline" {
    run_copy_click '({ writeText: async (value) => { written.push(value); } })'
    [ "$output" = '{"hidden":false,"label":"Copied","written":["ra clean --dry-run"]}' ] || { echo "$output"; return 1; }
}

@test "website copy button asks for a manual copy when the clipboard is missing or refuses" {
    run_copy_click 'undefined'
    [[ "$output" == *'"label":"Copy manually"'* ]] || { echo "$output"; return 1; }
    run_copy_click '({ writeText: async () => { throw new Error("denied"); } })'
    [[ "$output" == *'"label":"Copy manually"'* ]] || { echo "$output"; return 1; }
}

@test "website shows the running-raccoon logo and its own favicon" {
    check_page << 'PY'
images = [a.get("src") for t, a in tags if t == "img"]
assert images and set(images) == {"assets/logo-dark.png"}, images
icons = {a.get("rel"): a.get("href") for t, a in tags if t == "link"}
assert icons.get("icon") == "assets/favicon.png", icons
assert icons.get("apple-touch-icon") == "assets/apple-touch-icon.png", icons
PY
}

@test "website install offers curl and npm as tabs that work without JavaScript" {
    check_page << 'PY'
ids = {a.get("id") for _, a in tags}
radios = [a for t, a in tags if t == "input" and a.get("name") == "install-with"]
labels = {a.get("for") for t, a in tags if t == "label"}
assert len(radios) == 2, radios
assert sum(1 for a in radios if "checked" in a) == 1, radios
for radio in radios:
    assert radio["type"] == "radio" and radio["id"] in labels, radio
PY
}

@test "website has one light theme with a pink accent, readable, and no theme switch" {
    check_page << 'PY'
import re
sheet = (docs / "assets/site.css").read_text()
assert "color-scheme: light" in sheet and "color-scheme: dark" not in sheet
for gone in ("prefers-color-scheme", "data-theme", "invert(1)"):
    assert gone not in sheet, gone
def rgb(hexa):
    return [int(hexa[i:i + 2], 16) for i in (0, 2, 4)]
def luminance(hexa):
    channels = [c / 255 for c in rgb(hexa)]
    lin = [c / 12.92 if c <= 0.03928 else ((c + 0.055) / 1.055) ** 2.4 for c in channels]
    return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2]
def contrast(a, b):
    hi, lo = sorted((luminance(a), luminance(b)), reverse=True)
    return (hi + 0.05) / (lo + 0.05)
blocks = re.findall(r"\{([^{}]*--paper:[^{}]*)\}", sheet)
assert len(blocks) == 1, "one palette"
q = {k: v for k, v in re.findall(r"--([a-z-]+):\s*#([0-9a-f]{6})", blocks[0])}
assert min(rgb(q["paper"])) > 0xd0, q["paper"]
r, g, b = rgb(q["accent"])
assert r >= 0xb0 and g < 0x50 and b > g, "the accent is pink: %s" % q["accent"]
for name in ("accent", "ink", "muted"):
    assert contrast(q[name], q["paper"]) >= 4.5, (name, contrast(q[name], q["paper"]))
assert contrast(q["on-accent"], q["accent"]) >= 4.5, "button text on the accent"
themes = [a.get("content") for t, a in tags if t == "meta" and a.get("name") == "theme-color"]
assert themes == ["#" + q["paper"]], themes
assert not any(t == "button" and "theme" in a.get("class", "").split() for t, a in tags), "no theme switch"
assert [a.get("src") for t, a in tags if t == "script"] == ["assets/site.js"], "only the copy script"
assert not (docs / "assets/theme.js").exists()
PY
}

@test "website has a share card: Open Graph and Twitter tags and a 1200x630 PNG" {
    check_page << 'PY'
import struct
meta = {a.get("property") or a.get("name"): a.get("content") for t, a in tags if t == "meta"}
for key in ("og:title", "og:description", "og:image", "og:type", "og:url", "twitter:card"):
    assert meta.get(key), key
assert meta["og:image"].startswith("https://") and meta["og:image"].endswith("/assets/og.png"), meta["og:image"]
assert meta["twitter:card"] == "summary_large_image"
data = (docs / "assets/og.png").read_bytes()
assert data[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG"
assert struct.unpack(">II", data[16:24]) == (1200, 630), struct.unpack(">II", data[16:24])
PY
}

@test "website icons match the black and pink theme: dark ground, pink raccoon, opaque touch icon" {
    check_page << 'PY'
import struct, zlib

def decode(path):
    data = path.read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", path
    pos, idat = 8, b""
    while pos < len(data):
        length, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + length]
        pos += 12 + length
        if kind == b"IHDR":
            width, height, depth, ctype, _, _, interlace = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            idat += body
    assert depth == 8 and ctype in (2, 6) and interlace == 0, (path, depth, ctype, interlace)
    bpp = 4 if ctype == 6 else 3
    raw, stride, prev, at, rows = zlib.decompress(idat), width * bpp, bytearray(width * bpp), 0, []
    for _ in range(height):
        kind, line = raw[at], bytearray(raw[at + 1:at + 1 + stride])
        at += 1 + stride
        for x in range(stride):
            a = line[x - bpp] if x >= bpp else 0
            b = prev[x]
            c = prev[x - bpp] if x >= bpp else 0
            if kind == 1:
                line[x] = (line[x] + a) & 255
            elif kind == 2:
                line[x] = (line[x] + b) & 255
            elif kind == 3:
                line[x] = (line[x] + ((a + b) >> 1)) & 255
            elif kind == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[x] = (line[x] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        rows.append(line)
        prev = line
    pixels = [(r[i * bpp], r[i * bpp + 1], r[i * bpp + 2], r[i * bpp + 3] if bpp == 4 else 255)
              for r in rows for i in range(width)]
    return width, height, pixels

def shares(pixels):
    solid = [p for p in pixels if p[3] >= 200]
    dark = sum(1 for r, g, b, _ in solid if max(r, g, b) < 0x30)
    pink = sum(1 for r, g, b, _ in solid if r >= 0xd0 and g <= 0xa0 and b >= 0x80 and b > g)
    return dark / len(solid), pink / len(solid)

for name, least in (("favicon.png", 192), ("apple-touch-icon.png", 180)):
    width, height, pixels = decode(docs / "assets" / name)
    assert width == height >= least, (name, width, height)
    dark, pink = shares(pixels)
    assert dark >= 0.4 and pink >= 0.12, (name, "dark", dark, "pink", pink)
    if name == "apple-touch-icon.png":
        assert all(p[3] == 255 for p in pixels), "iOS rounds the corners itself and fills transparency with black"
    else:
        assert pixels[0][3] == 0, "the favicon keeps its rounded corners transparent"
PY
}

@test "website headline pairs the text colour with the accent on its second half" {
    check_page << 'PY'
import re
assert re.search(r'<h1>Free up disk space on your Mac, <span class="accent">from the terminal\.</span></h1>', page), "h1 markup"
sheet = (docs / "assets/site.css").read_text()
rule = re.search(r"h1 \.accent[^{]*\{([^{}]*)\}", sheet)
assert rule and "color: var(--accent)" in rule.group(1), rule
PY
}

@test "website animations run only when motion is allowed, and the terminal caret blinks" {
    check_page << 'PY'
import re
sheet = (docs / "assets/site.css").read_text()
start = sheet.index("@media (prefers-reduced-motion: no-preference) {")
depth, end = 0, start
for end in range(sheet.index("{", start), len(sheet)):
    depth += {"{": 1, "}": -1}.get(sheet[end], 0)
    if depth == 0:
        break
allowed = sheet[start:end + 1]
outside = sheet[:start] + sheet[end + 1:]
assert "@keyframes blink" in allowed and "@keyframes fade" in allowed, "caret and tab fade"
moving = [m for m in re.findall(r"animation:\s*([^;]+);", outside) if m.strip() != "none !important"]
assert not moving, moving
PY
}

@test "website wordmark keeps its name readable and colours the double o in the accent" {
    check_page << 'PY'
import re
assert '<span>Racc<span class="accent">oo</span>n</span>' in page, "wordmark markup"
sheet = (docs / "assets/site.css").read_text()
rule = re.search(r"\.brand \.accent[^{]*\{([^{}]*)\}", sheet)
assert rule and "color: var(--accent)" in rule.group(1), rule
PY
}

# GitHub Pages serves every file under docs/, so the ledgers read by visitors
# must name Raccoon. Mole's product names, upstream links, code and the
# catcher column of an incident row (scripts/audit_incidents.py reads it) stay.
@test "docs published on the site say Raccoon" {
    check_page << 'PY'
import re
allowed = re.compile(r"Mole( Mac\b| CLI \(| for Windows\b| version\b|-[A-Z0-9])")
hint = re.compile(r"(?<![\w./\-$|])mo (?:clean|uninstall|optimize|analy[sz]e|status|purge|installer|history|update|remove|touchid|slim)\b")
left = []
for name in ("incidents", "sync-archive", "weekly-audit", "SECURITY_DESIGN"):
    fence = False
    for number, line in enumerate((docs / f"{name}.md").read_text().splitlines(), 1):
        if line.lstrip().startswith(("```", "~~~")):
            fence = not fence
            continue
        if fence or "tw93" in line:
            continue
        if re.match(r"\| I-\d+ \|", line):
            line = line[: line.rstrip().rfind("|", 0, len(line.rstrip()) - 1) + 1]
        prose = re.sub(r"`[^`]*`", "", line)
        for found in re.finditer(r"\bMole\b", prose):
            if not allowed.match(prose[found.start():]):
                left.append(f"{name}.md:{number} Mole")
        for found in re.finditer(r"`(mo [^`]*)`", line):
            if hint.match(found.group(1)):
                left.append(f"{name}.md:{number} {found.group(1)}")
        if re.search(r"(?<![\w./~$-])mole(?![\w/-]|\.\w| V\d)", prose):
            left.append(f"{name}.md:{number} mole")
        if hint.search(prose):
            left.append(f"{name}.md:{number} mo hint")
assert not left, left[:8]
PY
}

# The README is the first page of the project and is what the npm package
# ships, so its links must resolve and its commands must exist.
@test "README links, images and in-page anchors resolve" {
    check_page << 'PY'
import re
text = (root / "README.md").read_text()
slugs = set()
for heading in re.findall(r"^#{1,6}\s+(.+)$", text, re.M):
    slug = re.sub(r"[^\w\- ]", "", re.sub(r"<[^>]+>|`", "", heading).strip().lower()).replace(" ", "-")
    slugs.add(slug)
targets = re.findall(r"\]\(([^)\s]+)\)|(?:href|src)=\"([^\"]+)\"", text)
broken = []
for markdown, attr in targets:
    target = markdown or attr
    if target.startswith(("http://", "https://", "mailto:")):
        continue
    if target.startswith("#"):
        if target[1:] not in slugs:
            broken.append(target)
    elif not (root / target.split("#")[0]).exists():
        broken.append(target)
assert not broken, broken
assert "file://" not in text and "/Users/" not in text.replace("/Users/you", ""), "no local paths"
PY
}

@test "README opens with the hero and fork notice, then installs, previews and lists every command" {
    check_page << 'PY'
import os, re, subprocess
text = (root / "README.md").read_text()
order = [text.index(marker) for marker in (
    "<h1>Raccoon</h1>",
    "> Raccoon is a modified fork of [Mole]",
    "## Install",
    "## Look before you sweep",
    "## Commands",
    "## Safety",
)]
assert order == sorted(order), order
assert "> [!IMPORTANT]" in text, "safety alert"
help_text = subprocess.run(
    [str(root / "mole"), "--help"], capture_output=True, text=True,
    env={**os.environ, "NO_COLOR": "1", "MOLE_TEST_NO_AUTH": "1"},
).stdout
commands = set(re.findall(r"^  ra ([a-z]+)\s", help_text, re.M))
assert {"clean", "uninstall", "optimize", "analyze", "status", "purge", "installer", "slim", "history", "touchid", "completion", "update", "remove"} <= commands, commands
table = text[text.index("## Commands"):text.index("<details>", text.index("## Commands"))]
listed = set(re.findall(r"^\| `ra ([a-z]+)`", table, re.M))
assert commands <= listed, sorted(commands - listed)
PY
}

@test "README code blocks only call commands that ra --help lists" {
    check_page << 'PY'
import os, re, subprocess
text = (root / "README.md").read_text()
help_text = subprocess.run(
    [str(root / "mole"), "--help"], capture_output=True, text=True,
    env={**os.environ, "NO_COLOR": "1", "MOLE_TEST_NO_AUTH": "1"},
).stdout
known = set(re.findall(r"^  ra ([a-z]+)\s", help_text, re.M)) | {"analyse"}
unknown = []
for block in re.findall(r"```(?:bash|sh)?\n(.*?)```", text, re.S):
    for line in block.splitlines():
        words = line.split("#")[0].split()
        if len(words) > 1 and words[0] == "ra" and not words[1].startswith("-") and words[1] not in known:
            unknown.append(line.strip())
assert not unknown, unknown
PY
}

@test "website type scale has at most eight sizes and takes them from tokens" {
    check_page << 'PY'
import re
sheet = (docs / "assets/site.css").read_text()
root = re.search(r":root\s*\{[^{}]*\}", sheet).group(0)
body = sheet.replace(root, "")
sizes = set(re.findall(r"font-size:\s*([^;]+);", body))
shorthand = re.findall(r"(?<![\w-])font:\s*([^;]+);", body)
assert len(sizes) <= 8, sorted(sizes)
for size in sizes:
    assert size.startswith(("var(--fs-", "clamp(")) or size.endswith("em") and not size.endswith("rem"), size
for value in shorthand:
    assert "var(--fs-" in value or value.strip() == "inherit", value
assert len(re.findall(r"--fs-[a-z]+:", root)) >= 4, "size tokens in :root"
PY
}

@test "website spacing sits on the 4px grid" {
    check_page << 'PY'
import re
sheet = (docs / "assets/site.css").read_text()
off = []
for prop, value in re.findall(r"(?m)^\s*((?:padding|margin|gap|row-gap|column-gap|top|right|bottom|left)[a-z-]*):\s*([^;]+);", sheet):
    for number, unit in re.findall(r"(-?[\d.]+)(px|rem)", value):
        pixels = abs(float(number)) * (16 if unit == "rem" else 1)
        if pixels and pixels % 4 and pixels != 9999:
            off.append(f"{prop}: {value}")
assert not off, off
PY
}

@test "website controls have hover, active, focus and disabled states" {
    check_page << 'PY'
import re
sheet = (docs / "assets/site.css").read_text()
assert re.search(r"(?m)^:focus-visible", sheet), "global focus ring"
missing = []
for selector in ("a", ".button", ".copy", ".tabs label", ".terminal label"):
    for state in ("hover", "active"):
        if not re.search(r"(?m)(^|,\s*)" + re.escape(selector) + ":" + state + r"\b", sheet):
            missing.append(f"{selector}:{state}")
assert not missing, missing
assert re.search(r"\.copy:disabled", sheet), "disabled copy button"
js = (docs / "assets/site.js").read_text()
assert "button.disabled = true" in js and "button.disabled = false" in js, "copy button is disabled while it reports"
PY
}

@test "website features cover the commands the README documents" {
    check_page << 'PY'
import re
section = re.search(r'<section[^>]*id="features".*?</section>', page, re.S).group(0)
named = set(re.findall(r"<code>ra ([a-z]+)</code>", section))
wanted = {"clean", "uninstall", "analyze", "status", "optimize", "purge", "history", "installer", "slim", "touchid"}
assert wanted <= named, sorted(wanted - named)
heading = re.search(r"<h2[^>]*>(.*?)</h2>", section).group(1)
assert "Six" not in heading, heading
PY
}

@test "website alternates section surfaces and keeps text readable on both" {
    check_page << 'PY'
import re
sheet = (docs / "assets/site.css").read_text()
def rgb(hexa):
    return [int(hexa[i:i + 2], 16) for i in (0, 2, 4)]
def luminance(hexa):
    lin = [c / 255 / 12.92 if c / 255 <= 0.03928 else ((c / 255 + 0.055) / 1.055) ** 2.4 for c in rgb(hexa)]
    return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2]
def contrast(a, b):
    hi, lo = sorted((luminance(a), luminance(b)), reverse=True)
    return (hi + 0.05) / (lo + 0.05)
q = dict(re.findall(r"--([a-z-]+):\s*#([0-9a-f]{6})", sheet))
assert "surface" in q and q["surface"] != q["paper"], "a second surface"
for name in ("ink", "muted", "accent"):
    assert contrast(q[name], q["surface"]) >= 4.5, (name, contrast(q[name], q["surface"]))
bands = re.findall(r'<section[^>]*class="[^"]*\bband\b[^"]*"[^>]*>', page)
assert len(bands) >= 2, bands
rule = re.search(r"\.band\s*\{([^{}]*)\}", sheet).group(1)
assert "var(--surface)" in rule, rule
PY
}

@test "website header offers an install button and marks the section in view" {
    check_page << 'PY'
import re
header = page[page.index("<header"):page.index("</header>")]
assert re.search(r'<a class="button primary[^"]*" href="#install">', header), "install button in the header"
js = (docs / "assets/site.js").read_text()
assert 'typeof IntersectionObserver === "function"' in js, "guarded observer"
assert "aria-current" in js
assert re.search(r"nav a\[aria-current\]", (docs / "assets/site.css").read_text()), "style for the current link"
PY
    command -v node > /dev/null 2>&1 || skip "node is not installed"
    run node - "$PROJECT_ROOT/docs/assets/site.js" << 'JS'
const fs = require("fs");
const script = process.argv[2];
const attrs = new Map();
const link = (hash) => ({
    getAttribute: () => hash,
    setAttribute: (name, value) => attrs.set(hash, [name, value]),
    removeAttribute: (name) => { if (attrs.has(hash)) attrs.delete(hash); },
});
const links = [link("#install"), link("#features"), link("#scripting")];
const hero = { id: "hero" };
const sections = { install: { id: "install" }, features: { id: "features" }, scripting: { id: "scripting" } };
const document = {
    querySelectorAll: (selector) => (selector.startsWith("nav a") ? links : []),
    getElementById: (id) => sections[id] || null,
    querySelector: (selector) => (selector === ".hero" ? hero : null),
};
let callback;
class Observer {
    constructor(handler) { callback = handler; }
    observe() {}
}
new Function("document", "navigator", "setTimeout", "IntersectionObserver", fs.readFileSync(script, "utf8"))(document, {}, () => {}, Observer);
callback([{ isIntersecting: true, target: sections.features }]);
const first = [...attrs.keys()];
callback([{ isIntersecting: true, target: sections.scripting }]);
const second = [...attrs.keys()];
const value = attrs.get("#scripting");
callback([{ isIntersecting: true, target: hero }]);
console.log(JSON.stringify({ first, second, value, top: [...attrs.keys()] }));
JS
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    [ "$output" = '{"first":["#features"],"second":["#scripting"],"value":["aria-current","true"],"top":[]}' ] || { echo "$output"; return 1; }
}

@test "website terminal has window chrome and the page stays within narrow screens and reduced motion" {
    check_page << 'PY'
import re
caption = re.search(r"<figcaption>(.*?)</figcaption>", page, re.S).group(1)
assert '<span class="dots" aria-hidden="true">' in caption, caption
sheet = (docs / "assets/site.css").read_text()
panel = re.search(r"\n\.panel\s*\{([^{}]*)\}", sheet).group(1)
assert re.search(r"min-height:\s*4\d\dpx", panel), "all panels share one height"
cards = re.search(r"\n\.commands\s*\{([^{}]*)\}", sheet).group(1)
assert "grid-template-columns" in cards and "overflow-wrap" in re.search(r"\n\.commands > div\s*\{([^{}]*)\}", sheet).group(1)
narrow = sheet[sheet.index("@media (max-width: 900px)"):sheet.index("@media (prefers-reduced-motion: no-preference)")]
assert re.search(r"\.commands[^{]*\{[^{}]*grid-template-columns:\s*minmax\(0, 1fr\)", narrow), "cards stack on narrow screens"
assert re.search(r"nav \.button\s*\{[^{}]*display:\s*none", narrow), "the sticky-header install button is hidden where the header is not sticky"
start = sheet.index("@media (prefers-reduced-motion: no-preference)")
depth, end = 0, start
for end in range(sheet.index("{", start), len(sheet)):
    depth += {"{": 1, "}": -1}.get(sheet[end], 0)
    if depth == 0:
        break
outside = sheet[:start] + sheet[end + 1:]
outside = re.sub(r"@keyframes[^{]*\{(?:[^{}]*\{[^{}]*\})*[^{}]*\}", "", outside)
assert not re.search(r"(?<![\w-])transform:", outside), "movement only when motion is allowed"
PY
}

@test "website headings use the system rounded face, body and code keep theirs" {
    check_page << 'PY'
import re
sheet = (docs / "assets/site.css").read_text()
assert re.search(r"--round:\s*ui-rounded,[^;]*var\(--sans\);", sheet), "rounded face with a system fallback"
for selector in ("h1", "h2", "h3"):
    body = "".join(re.findall(r"\n(?:[^{}\n]*,\n)*%s\s*\{([^{}]*)\}" % selector, sheet))
    assert "font-family: var(--round);" in body, selector
assert sheet.count("var(--round)") == 3, "headings only"
assert "@font-face" not in sheet
PY
}

@test "README shows a screenshot of the website that stays small" {
    check_page << 'PY'
import re, struct
readme = (docs.parent / "README.md").read_text()
shot = docs / "img/website.png"
assert re.search(r'<a href="https://lnardev\.github\.io/raccoon/">\s*<img src="\./docs/img/website\.png" alt="[^"]{20,}"', readme), "linked screenshot with alt text"
assert readme.index("docs/img/website.png") < readme.index("\n## Install"), "screenshot sits above Install"
data = shot.read_bytes()
assert data[:8] == b"\x89PNG\r\n\x1a\n" and struct.unpack(">I", data[16:20])[0] == 1200
assert len(data) <= 400_000, len(data)
PY
}
