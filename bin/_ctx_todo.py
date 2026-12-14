"""Count TODO.md checklist items for ctx-remind and ctx-save.

Usage  _ctx_todo.py warn <context dir>   Print a ctx-save warning when TODO.md has no items.
"""
import os
import re
import sys

_OPEN = re.compile(r"\s*[-*] \[ \]\s*(.*)$")
_ITEM = re.compile(r"\s*[-*] \S")


def scan(path):
    """Return (open item texts, whether any list item exists) with HTML comments removed."""
    try:
        with open(path, encoding="utf-8-sig", errors="replace") as f:
            text = re.sub(r"<!--.*?-->", "", f.read(), flags=re.S)
    except OSError:
        return [], False
    lines = text.splitlines()
    opened = [m.group(1).strip() for m in (_OPEN.match(l) for l in lines) if m]
    return opened, any(_ITEM.match(l) for l in lines)


if __name__ == "__main__":
    sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
    import _ctx_compat
    _ctx_compat.ensure_utf8_stdio()
    if len(sys.argv) == 3 and sys.argv[1] == "warn":
        path = os.path.join(sys.argv[2], "TODO.md")
        if not scan(path)[1]:
            print("ctx-save: %s has no items. Write the current task there before the next file edit "
                  "(one line is enough)." % path)
    else:
        sys.exit(__doc__.strip())
