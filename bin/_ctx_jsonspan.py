"""Add, remove, or replace a single JSON member or item without modifying other bytes.

Used by ctx-install to edit tool hook configs while preserving unrelated entries.
Removing what add inserted restores the original bytes.
"""
import json
import re

_SCALAR = re.compile(r"-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][-+]?\d+)?|true|false|null")
_WS = " \t\r\n"


class Node:
    """Byte span [start, end) for one JSON value."""

    def __init__(self, kind, start):
        self.kind, self.start, self.end = kind, start, None
        self.keys, self.kids = [], []

    def index(self, name):
        for i, (k, _) in enumerate(self.keys):
            if k == name:
                return i
        return -1

    def get(self, name):
        i = self.index(name)
        return self.kids[i] if i >= 0 else None

    def span(self, i):
        """Return [start, end) for member or item i (objects start at the key)."""
        return (self.keys[i][1] if self.kind == "obj" else self.kids[i].start), self.kids[i].end


def _reject(name):
    raise ValueError("non-JSON value %s" % name)


def parse(text):
    """Validate with json.loads first, then record byte positions."""
    try:
        json.loads(text, parse_constant=_reject)
    except ValueError as e:
        raise ValueError("failed to parse JSON (%s)" % e)
    root, end = _value(text, _skip(text, 0))
    if _skip(text, end) != len(text):
        raise ValueError("trailing characters after JSON")
    return root


def _skip(t, i):
    while i < len(t) and t[i] in _WS:
        i += 1
    return i


def _string_end(t, i):
    j = i + 1
    while t[j] != '"':
        j += 2 if t[j] == "\\" else 1
    return j + 1


def _value(t, i):
    if t[i] in "{[":
        n = Node("obj" if t[i] == "{" else "arr", i)
        j = _skip(t, i + 1)
        if t[j] in "}]":
            n.end = j + 1
            return n, n.end
        while True:
            if n.kind == "obj":
                k = _string_end(t, j)
                n.keys.append((json.loads(t[j:k]), j))
                j = _skip(t, _skip(t, k) + 1)
            v, j = _value(t, j)
            n.kids.append(v)
            j = _skip(t, j)
            if t[j] != ",":
                n.end = j + 1
                return n, n.end
            j = _skip(t, j + 1)
    n = Node("val", i)
    n.end = _string_end(t, i) if t[i] == '"' else _SCALAR.match(t, i).end()
    return n, n.end


def _line_indent(t, i):
    s = t.rfind("\n", 0, i) + 1
    e = s
    while e < len(t) and t[e] in " \t":
        e += 1
    return t[s:e]


def _eol(t):
    return "\r\n" if "\r\n" in t else "\n"


def _dump(value, indent, eol="\n"):
    if indent is None:
        return json.dumps(value, ensure_ascii=False)
    return json.dumps(value, ensure_ascii=False, indent=2).replace("\n", eol + indent)


def add(t, node, value, name=None):
    """Insert value into an object (with name) or array, matching existing indentation."""
    key = "" if name is None else json.dumps(name, ensure_ascii=False) + ": "
    eol = _eol(t)
    n = len(node.kids)
    if n == 0:
        outer = _line_indent(t, node.start)
        inner = outer + "  "
        return t[:node.start + 1] + eol + inner + key + _dump(value, inner, eol) + eol + outer + t[node.end - 1:]
    start, end = node.span(n - 1)
    if n > 1:
        sep = t[node.span(n - 2)[1]:start]
    else:
        gap = t[node.start + 1:start]
        sep = "," + (gap if "\n" in gap else " ")
    indent = sep[sep.rfind("\n") + 1:] if "\n" in sep else None
    return t[:end] + sep + key + _dump(value, indent, eol) + t[end:]


def remove(t, node, i):
    """Remove member or item i, collapsing a single-item container to {} or []."""
    start, end = node.span(i)
    if len(node.kids) == 1:
        return t[:node.start + 1] + t[node.end - 1:]
    if i > 0:
        # Cutting from the end of item i-1 also drops the separator that add inserted.
        return t[:node.span(i - 1)[1]] + t[end:]
    return t[:start] + t[node.span(1)[0]:]


def replace(t, node, i, value):
    """Replace value i while preserving single-line vs multi-line layout."""
    v = node.kids[i]
    indent = _line_indent(t, v.start) if "\n" in t[v.start:v.end] else None
    return t[:v.start] + _dump(value, indent, _eol(t)) + t[v.end:]
