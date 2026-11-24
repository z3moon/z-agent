"""Read STRATEGY.md for str-status, ctx-status, and ctx-impact.

The frontmatter is a flat YAML subset. Values may be bare, "double" or 'single' quoted, and
followed by a ` # comment`. Lists are flow (`[a, b]`, where `[]` is empty) or block (`key:`
then `- item` lines). Keys and layer names are lowercased. A UTF-8 BOM and CRLF are accepted.
"""
import datetime
import re

FILE_LAYERS = (("okr", "okr_file"), ("promo", "promo_file"))
# okr and promo live in okr_file and promo_file, so only these layers need a section.
SECTION_LAYERS = ("deadlines", "non_goals")
KNOWN_LAYERS = ("okr", "promo", "deadlines", "non_goals")
SECTIONS = {
    "focus": ("Focus This Quarter", "Focus", "이번 분기 집중"),
    "deadlines": ("Deadlines & Gates", "Deadlines", "마감"),
    "non_goals": ("Non-Goals", "하지 않을 것"),
}
MAX_LINES = 60

_KEY = re.compile(r"([A-Za-z_][\w-]*)\s*:(.*)$")
_ITEM = re.compile(r"\s*-(?:\s+(.*))?$")
_QUOTED = re.compile(r"\"([^\"]*)\"|'([^']*)'")
_DATE = re.compile(r"\d{4}-\d{2}-\d{2}$")


def _scalar(v):
    v = v.strip()
    m = _QUOTED.match(v)
    if m:
        return m.group(1) if m.group(1) is not None else m.group(2)
    return re.sub(r"(?:^|\s)#.*$", "", v).strip()


def _value(v):
    v = _scalar(v)
    if v.startswith("[") and v.endswith("]"):
        return [x for x in (_scalar(i) for i in v[1:-1].split(",")) if x]
    return v


def _frontmatter(lines):
    fm, last = {}, None
    for line in lines:
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        item = _ITEM.match(line)
        if item and last is not None:
            if not isinstance(fm[last], list):
                fm[last] = []
            v = _scalar(item.group(1) or "")
            if v:
                fm[last].append(v)
            continue
        m = _KEY.match(line)
        last = None
        if m:
            key = m.group(1).lower()
            fm[key] = _value(m.group(2))
            if fm[key] == "":
                last = key
    return fm


class Strategy(object):
    def __init__(self, path):
        with open(path, encoding="utf-8-sig", errors="replace") as f:
            lines = f.read().split("\n")
        if lines[-1] == "":
            lines.pop()
        self.line_count = len(lines)
        self.fm, start = {}, 0
        if lines and lines[0].strip() == "---":
            for i in range(1, len(lines)):
                if lines[i].strip() == "---":
                    self.fm, start = _frontmatter(lines[1:i]), i + 1
                    break
        self.body = re.sub(r"<!--.*?-->", "", "\n".join(lines[start:]), flags=re.S)

    def get(self, key):
        v = self.fm.get(key, "")
        return ", ".join(v) if isinstance(v, list) else v

    @property
    def layers(self):
        """Active layer names, or None when active_layers is unset, which keeps every layer on."""
        v = self.fm.get("active_layers", "")
        if v == "":
            return None
        return [x.lower() for x in (v if isinstance(v, list) else re.split(r"[\s,]+", v)) if x]

    def layer_on(self, name):
        layers = self.layers
        return layers is None or name in layers

    def date(self, key):
        """The value as a date, or None when unset or not YYYY-MM-DD."""
        v = self.get(key)
        if _DATE.match(v):
            try:
                return datetime.date.fromisoformat(v)
            except ValueError:
                pass
        return None

    def section(self, name):
        """Non-blank lines under the section heading, or None when the heading is missing."""
        alias = "|".join(re.escape(a) for a in SECTIONS[name])
        m = re.search(r"^## (?:%s)[ \t]*$\n?(.*?)(?=^## |\Z)" % alias, self.body, re.S | re.M | re.I)
        return [l for l in m.group(1).strip().splitlines() if l.strip()] if m else None

    def unknown_layers(self):
        """Layer names listed in active_layers that are not in KNOWN_LAYERS."""
        seen = []
        for n in self.layers or []:
            if n not in KNOWN_LAYERS and n not in seen:
                seen.append(n)
        return seen

    def missing_file_keys(self):
        """(layer, key) pairs for file-backed layers listed in active_layers without a file key."""
        layers = self.layers or []
        return [(layer, key) for layer, key in FILE_LAYERS if layer in layers and not self.get(key)]

    def missing_sections(self):
        """Layers listed in active_layers whose section heading is missing."""
        return [n for n in SECTION_LAYERS if n in (self.layers or []) and self.section(n) is None]
