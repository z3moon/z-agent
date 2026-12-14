"""Global config (language and publish_confirm) and workspace language resolution, plus turn-reminder formatting.

Shared by ctx-config, ctx-setup, ctx-install, ctx-remind, ctx-hook, and ctx-status.
Global settings live in ~/.config/z-agent/config.json (overridable via Z_AGENT_CONFIG).
Every key in DEFAULTS is written to the global file with its default so users can see the options.
Workspace overrides live as optional reply_language and context_language fields in workspace.json.
"""
import json
import os
import re
import sys
import unicodedata

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import _ctx_compat  # noqa: E402

KEYS = ("reply_language", "context_language")
PUBLISH_KEY = "publish_confirm"
PUBLISH_VALUES = ("off", "ask", "force_ask", "deny")
# Global keys in file order. A new config key must get a default here so installs show it.
DEFAULTS = (("reply_language", "auto"), ("context_language", "auto"), (PUBLISH_KEY, "off"))
MAX_LEN = 40
AUTO_VALUES = frozenset(("auto", "none"))
# Reject punctuation that could break prompt structure or shell/Markdown formatting.
_FORBIDDEN = frozenset("`\"'{}[]<>;\\|#:")
_BAD_CATS = frozenset(("Cc", "Cf", "Cs", "Zl", "Zp"))
_CODE_MAP = {
    "ar": "Arabic",
    "de": "German",
    "en": "English",
    "es": "Spanish",
    "fr": "French",
    "hi": "Hindi",
    "id": "Indonesian",
    "it": "Italian",
    "ja": "Japanese",
    "ko": "Korean",
    "nl": "Dutch",
    "pl": "Polish",
    "pt": "Portuguese",
    "pt-br": "Brazilian Portuguese",
    "ru": "Russian",
    "th": "Thai",
    "tr": "Turkish",
    "vi": "Vietnamese",
    "zh": "Chinese",
    "zh-cn": "Simplified Chinese",
    "zh-hans": "Simplified Chinese",
    "zh-hant": "Traditional Chinese",
    "zh-tw": "Traditional Chinese",
}


def global_path():
    """Return the global config file path, honoring Z_AGENT_CONFIG for tests."""
    override = os.environ.get("Z_AGENT_CONFIG")
    if override:
        return _ctx_compat.expand_user(override)
    return os.path.join(_ctx_compat.home_dir(), ".config", "z-agent", "config.json")


def short_path(path):
    return _ctx_compat.short_path(path)


def normalize(raw):
    """Validate and normalize a language value, returning 'auto' or a display name."""
    if not isinstance(raw, str):
        raise ValueError("language value must be a string")
    if any(unicodedata.category(c) in _BAD_CATS or (c.isspace() and c != " ") for c in raw):
        raise ValueError("language value cannot contain control characters, newlines, or non-space whitespace")
    val = re.sub(r" +", " ", raw.strip())
    if not val:
        raise ValueError("language value cannot be empty")
    if len(val) > MAX_LEN:
        raise ValueError("language value exceeds %d characters (%d)" % (MAX_LEN, len(val)))
    if val.startswith("-"):
        raise ValueError("language value cannot start with '-'")
    if any(c in _FORBIDDEN for c in val):
        raise ValueError("language value contains disallowed punctuation")
    if not any(c.isalpha() for c in val):
        raise ValueError("language value must contain at least one letter")
    low = val.lower().replace("_", "-")
    if low in AUTO_VALUES:
        return "auto"
    if low in _CODE_MAP:
        return _CODE_MAP[low]
    return val


def normalize_publish(raw):
    """Validate a publish_confirm value."""
    if raw not in PUBLISH_VALUES:
        raise ValueError("publish_confirm must be one of %s" % ", ".join(PUBLISH_VALUES))
    return raw


def normalize_key(key, raw):
    return normalize_publish(raw) if key == PUBLISH_KEY else normalize(raw)


def publish_confirm():
    """Return the effective publish_confirm value. A missing file or key is off, anything unreadable is force_ask."""
    path = global_path()
    if not os.path.lexists(path):
        return "off"
    try:
        data = read_json_strict(path, allow_symlink=True)
    except (OSError, ValueError):
        return "force_ask"
    if PUBLISH_KEY not in data:
        return "off"
    return data[PUBLISH_KEY] if data[PUBLISH_KEY] in PUBLISH_VALUES else "force_ask"


def normalize_quiet(raw):
    """Return the normalized language value, or None if invalid."""
    try:
        return normalize(raw)
    except ValueError:
        return None


def read_json_quiet(path):
    """Read a JSON object from path, returning an empty dict on missing or broken files."""
    if not path or not os.path.isfile(path):
        return {}
    try:
        with open(path, encoding="utf-8-sig", errors="replace") as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def read_json_strict(path, allow_symlink=False):
    """Read a JSON object from path, returning {} if absent and raising ValueError on links or bad JSON."""
    if not os.path.lexists(path):
        return {}
    if _ctx_compat.is_link(path):
        if not allow_symlink:
            raise ValueError("config path is a symlink (%s); leaving untouched" % short_path(path))
        if not os.path.exists(path):
            raise ValueError("config path is a broken symlink (%s -> %s)" % (short_path(path), _ctx_compat.read_link(path)))
    if not os.path.isfile(path):
        raise ValueError("config path is not a regular file (%s)" % short_path(path))
    with open(path, encoding="utf-8-sig") as f:
        try:
            data = json.load(f)
        except ValueError as e:
            raise ValueError("invalid JSON in %s (%s)" % (short_path(path), e))
    if not isinstance(data, dict):
        raise ValueError("JSON root must be an object in %s" % short_path(path))
    return data


def inspect_file(path):
    """Validate an existing config file and its known language keys, returning (data, warnings)."""
    if not os.path.lexists(path):
        return {}, []
    try:
        data = read_json_strict(path, allow_symlink=True)
    except (OSError, ValueError) as e:
        return {}, [str(e)]
    warns = []
    for key in KEYS:
        if key in data and normalize_quiet(data[key]) is None:
            warns.append("invalid %s value in %s (ignored)" % (key, short_path(path)))
    if PUBLISH_KEY in data and data[PUBLISH_KEY] not in PUBLISH_VALUES:
        warns.append("invalid %s value in %s (treated as force_ask)" % (PUBLISH_KEY, short_path(path)))
    return data, warns


def missing_defaults(data):
    return [k for k, _ in DEFAULTS if k not in data]


def write_json_atomic(path, data, sweep=False):
    """Write data as indented UTF-8 JSON through a temp file so readers never see partial writes."""
    parent = os.path.dirname(path) or "."
    base = os.path.basename(path)
    os.makedirs(parent, exist_ok=True)
    if sweep:
        # Callers set sweep only while holding an exclusive lock, so leftover pid temps are from killed runs.
        for name in os.listdir(parent):
            if name.startswith(base + ".") and name.endswith(".tmp") and name[len(base) + 1:-4].isdigit():
                try:
                    os.unlink(os.path.join(parent, name))
                except OSError:
                    pass
    mode = None
    if os.path.exists(path):
        mode = os.stat(path).st_mode & 0o7777
    tmp = "%s.%d.tmp" % (path, os.getpid())
    try:
        with open(tmp, "w", encoding="utf-8", newline="\n") as f:
            json.dump(data, f, indent=2, ensure_ascii=False)
            f.write("\n")
        if mode is not None and not _ctx_compat.IS_WINDOWS:
            os.chmod(tmp, mode)
        _ctx_compat.atomic_replace(tmp, path)
    except BaseException:
        try:
            if os.path.exists(tmp):
                os.unlink(tmp)
        except OSError:
            pass
        raise


def resolve(ws_dir=None):
    """Merge global and workspace language settings.

    Returns {key: (effective_or_None, source)} where source is 'workspace', 'global', or 'default'.
    """
    g_raw = read_json_quiet(global_path())
    w_raw = read_json_quiet(os.path.join(ws_dir, "workspace.json")) if ws_dir else {}
    out = {}
    for key in KEYS:
        w_val = normalize_quiet(w_raw.get(key)) if key in w_raw else None
        if w_val is not None:
            out[key] = (None if w_val == "auto" else w_val, "workspace")
            continue
        g_val = normalize_quiet(g_raw.get(key)) if key in g_raw else None
        if g_val is not None and g_val != "auto":
            out[key] = (g_val, "global")
        else:
            out[key] = (None, "default")
    return out


def has_custom(res):
    """Return True when any setting is active or explicitly overridden at workspace scope."""
    return any(val is not None or src == "workspace" for val, src in res.values())


def format_summary(res):
    """Format resolved settings as a compact one-line summary."""
    parts = []
    for label, key in (("reply", "reply_language"), ("context", "context_language")):
        val, src = res[key]
        shown = val or "auto"
        if src != "default":
            parts.append("%s=%s (%s)" % (label, shown, src))
        else:
            parts.append("%s=%s" % (label, shown))
    return ", ".join(parts)


def turn_line(res, include_context):
    """Build the single-line language reminder for [z-agent turn], or '' when inactive."""
    reply = res["reply_language"][0]
    ctx = res["context_language"][0] if include_context else None
    parts = []
    if reply:
        parts.append(
            "reply in %s (every reply, except verbatim quotes, code/paths/commands, "
            "or if the user asks for another language)" % reply
        )
    if ctx:
        parts.append(
            "write context files in %s (keep script-parsed English headings/fields, "
            "original-language quotes, and existing history/ unchanged)" % ctx
        )
    if not parts:
        return ""
    return "- Language: " + "; ".join(parts) + "."


def update_file(path, updates, unsets, is_global=False, sweep=False):
    """Apply validated updates and unsets to a JSON config file, returning (changed, new_dict).

    In global scope, unset resets a key to its default and missing keys are filled with defaults.
    """
    old = read_json_strict(path)
    new = dict(old)
    defaults = dict(DEFAULTS)
    for key in unsets:
        if is_global:
            new[key] = defaults[key]
        else:
            new.pop(key, None)
    for key, raw in updates.items():
        new[key] = normalize_key(key, raw)
    if is_global:
        for key, val in DEFAULTS:
            new.setdefault(key, val)
    if new == old:
        return False, new
    write_json_atomic(path, new, sweep=sweep)
    return True, new


def _cli_validate(args):
    for raw in args:
        try:
            print(normalize(raw))
        except ValueError as e:
            sys.stderr.write("ctx: %s\n" % e)
            sys.exit(1)


def _cli_setup_apply(args):
    """Apply ctx-setup flags, fill missing defaults, and print KIND<TAB>message lines."""
    flags = {"--reply-lang": "reply_language", "--context-lang": "context_language",
             "--publish-confirm": PUBLISH_KEY}
    updates = {}
    i = 0
    while i < len(args):
        flag = args[i]
        if flag in flags and i + 1 < len(args):
            updates[flags[flag]] = args[i + 1]
            i += 2
        else:
            sys.stderr.write("ctx: unexpected argument: %s\n" % flag)
            sys.exit(1)
    path = global_path()
    shown = short_path(path)
    data, warns = inspect_file(path)
    missing = [k for k in missing_defaults(data) if k not in updates] if not warns else []
    fixed = []
    # Never write through a symlinked config. Report what is missing instead.
    if os.path.islink(path) and missing and not updates:
        print("WARN\tconfig: %s is a symlink missing %s; add them with their defaults in the link target"
              % (shown, ", ".join(missing)))
    elif updates or missing:
        try:
            changed, _ = update_file(path, updates, (), is_global=True)
        except (OSError, ValueError) as e:
            sys.stderr.write("ctx: %s\n" % e)
            sys.exit(1)
        if changed and missing:
            fixed.append("added defaults for %s" % ", ".join(missing))
        if changed and updates:
            fixed.append("set %s" % ", ".join(sorted(updates)))
        data, warns = inspect_file(path)
    if warns:
        print("WARN\tconfig: %s" % "; ".join(warns))
        return
    if fixed:
        print("FIX\tconfig: %s (%s)" % ("; ".join(fixed), shown))
    print("OK\tlanguage: %s" % format_summary(resolve(None)))
    print("OK\tpublish_confirm: %s" % publish_confirm())


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "validate":
        _cli_validate(sys.argv[2:])
    elif cmd == "setup":
        _cli_setup_apply(sys.argv[2:])
    else:
        sys.exit(__doc__.strip())
