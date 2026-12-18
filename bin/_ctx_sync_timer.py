"""OS timer generation, installation, and removal for z-sync.

Supports Linux systemd user timers, macOS launchd, Windows Task Scheduler,
and a cron line fallback.
"""
import os
import platform
import shlex
import shutil
import subprocess
import sys
import xml.sax.saxutils

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import _ctx_compat  # noqa: E402
import _ctx_sync  # noqa: E402

PLATFORMS = ("systemd", "launchd", "taskscheduler", "cron")
UNIT_NAME = "z-sync"
LAUNCHD_LABEL = "com.z-agent.sync"
WIN_TASK_NAME = "z-agent-sync"


def detect_platform():
    if _ctx_compat.IS_WINDOWS:
        return "taskscheduler"
    if sys.platform == "darwin":
        return "launchd"
    if platform.system().lower() == "linux" and shutil.which("systemctl"):
        return "systemd"
    return "cron"


def _z_sync_path():
    return os.path.join(os.path.dirname(os.path.realpath(__file__)), "z-sync")


def _cron_schedule(tick_sec):
    mins = max(1, (tick_sec + 59) // 60)
    if mins == 1:
        return "* * * * *"
    if mins < 60:
        return "*/%d * * * *" % mins
    hrs = max(1, mins // 60)
    if hrs < 24:
        return "0 */%d * * *" % hrs
    return "0 0 * * *"


def _systemd_escape(val):
    return val.replace("\\", "\\\\").replace('"', '\\"').replace("%", "%%").replace("$", "$$")


def cron_line(tick_sec):
    py = shlex.quote(sys.executable).replace("%", "\\%")
    script = shlex.quote(_z_sync_path()).replace("%", "\\%")
    sched = _cron_schedule(tick_sec)
    prefix = "nice -n 19 ionice -c3 " if platform.system().lower() == "linux" else "nice -n 19 "
    return "%s %s%s %s run" % (sched, prefix, py, script)


def render_systemd(tick_sec):
    py = _systemd_escape(sys.executable)
    script = _systemd_escape(_z_sync_path())
    service = (
        "[Unit]\n"
        "Description=z-agent periodic git repository sync\n\n"
        "[Service]\n"
        "Type=oneshot\n"
        "Nice=19\n"
        "IOSchedulingClass=idle\n"
        'ExecStart="%s" "%s" run\n' % (py, script)
    )
    timer = (
        "[Unit]\n"
        "Description=Run z-agent periodic git repository sync\n\n"
        "[Timer]\n"
        "OnStartupSec=30s\n"
        "OnUnitActiveSec=%ds\n"
        "AccuracySec=5s\n\n"
        "[Install]\n"
        "WantedBy=timers.target\n" % tick_sec
    )
    base = os.path.join(_ctx_compat.home_dir(), ".config", "systemd", "user")
    return {
        os.path.join(base, UNIT_NAME + ".service"): service,
        os.path.join(base, UNIT_NAME + ".timer"): timer,
    }


def render_launchd(tick_sec):
    esc = xml.sax.saxutils.escape
    py = esc(sys.executable)
    script = esc(_z_sync_path())
    log_path = esc(os.path.join(_ctx_sync.state_dir(), "launchd.log"))
    plist = (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
        '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
        '<plist version="1.0">\n'
        "<dict>\n"
        "  <key>Label</key><string>%s</string>\n"
        "  <key>ProgramArguments</key>\n"
        "  <array>\n"
        "    <string>%s</string>\n"
        "    <string>%s</string>\n"
        "    <string>run</string>\n"
        "  </array>\n"
        "  <key>StartInterval</key><integer>%d</integer>\n"
        "  <key>RunAtLoad</key><true/>\n"
        "  <key>Nice</key><integer>19</integer>\n"
        "  <key>StandardOutPath</key><string>%s</string>\n"
        "  <key>StandardErrorPath</key><string>%s</string>\n"
        "</dict>\n"
        "</plist>\n" % (LAUNCHD_LABEL, py, script, tick_sec, log_path, log_path)
    )
    path = os.path.join(_ctx_compat.home_dir(), "Library", "LaunchAgents", LAUNCHD_LABEL + ".plist")
    return {path: plist}


def taskscheduler_cmd(tick_sec, action="install"):
    if action == "uninstall":
        return ["schtasks", "/Delete", "/TN", WIN_TASK_NAME, "/F"]
    if action == "status":
        return ["schtasks", "/Query", "/TN", WIN_TASK_NAME]
    mins = max(1, (tick_sec + 59) // 60)
    tr = '"%s" "%s" run' % (sys.executable, _z_sync_path())
    if mins >= 1440:
        days = max(1, mins // 1440)
        return ["schtasks", "/Create", "/F", "/SC", "DAILY", "/MO", str(days), "/TN", WIN_TASK_NAME, "/TR", tr]
    return ["schtasks", "/Create", "/F", "/SC", "MINUTE", "/MO", str(mins), "/TN", WIN_TASK_NAME, "/TR", tr]


def _run(argv, dry_run=False):
    if dry_run:
        print("DRY-RUN:", " ".join(argv))
        return 0, "", ""
    try:
        p = subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE, encoding="utf-8", errors="replace")
    except OSError as e:
        return 127, "", str(e)
    return p.returncode, p.stdout, p.stderr


def install(tick_sec, plat="auto", dry_run=False):
    p = detect_platform() if plat == "auto" else plat
    if p == "cron":
        print("Add this line to your crontab (crontab -e):")
        print(cron_line(tick_sec))
        return 0
    if p == "systemd":
        files = render_systemd(tick_sec)
        for path, content in files.items():
            if dry_run:
                print("--- %s ---\n%s" % (_ctx_compat.short_path(path), content.rstrip()))
            else:
                os.makedirs(os.path.dirname(path), exist_ok=True)
                _ctx_compat.write_text_lf(path, content)
                print("wrote %s" % _ctx_compat.short_path(path))
        if not dry_run and not shutil.which("systemctl"):
            print("systemctl not found; files written. Cron fallback:")
            print(cron_line(tick_sec))
            return 0
        _run(["systemctl", "--user", "daemon-reload"], dry_run=dry_run)
        rc, _, err = _run(["systemctl", "--user", "enable", "--now", UNIT_NAME + ".timer"], dry_run=dry_run)
        if rc != 0:
            sys.stderr.write("z-sync: systemctl failed: %s\n" % err.strip())
            print("Cron fallback:")
            print(cron_line(tick_sec))
            return rc
        if not dry_run:
            print("enabled %s.timer (tick %ds)" % (UNIT_NAME, tick_sec))
        return 0
    if p == "launchd":
        files = render_launchd(tick_sec)
        plist_path = next(iter(files))
        content = files[plist_path]
        if dry_run:
            print("--- %s ---\n%s" % (_ctx_compat.short_path(plist_path), content.rstrip()))
        else:
            os.makedirs(_ctx_sync.state_dir(), exist_ok=True)
            os.makedirs(os.path.dirname(plist_path), exist_ok=True)
            _ctx_compat.write_text_lf(plist_path, content)
            print("wrote %s" % _ctx_compat.short_path(plist_path))
        _run(["launchctl", "unload", plist_path], dry_run=dry_run)
        rc, _, err = _run(["launchctl", "load", "-w", plist_path], dry_run=dry_run)
        if rc != 0:
            sys.stderr.write("z-sync: launchctl failed: %s\n" % err.strip())
            return rc
        return 0
    if p == "taskscheduler":
        cmd = taskscheduler_cmd(tick_sec, "install")
        rc, _, err = _run(cmd, dry_run=dry_run)
        if rc != 0:
            sys.stderr.write("z-sync: schtasks failed: %s\n" % err.strip())
            return rc
        if not dry_run:
            print("installed scheduled task %s (tick %ds)" % (WIN_TASK_NAME, tick_sec))
        return 0
    raise ValueError("unknown platform: %s" % p)


def uninstall(plat="auto", dry_run=False):
    p = detect_platform() if plat == "auto" else plat
    if p == "cron":
        print("Remove the z-sync line from your crontab (crontab -e).")
        return 0
    if p == "systemd":
        if dry_run or shutil.which("systemctl"):
            _run(["systemctl", "--user", "disable", "--now", UNIT_NAME + ".timer"], dry_run=dry_run)
        base = os.path.join(_ctx_compat.home_dir(), ".config", "systemd", "user")
        for suffix in (".timer", ".service"):
            fp = os.path.join(base, UNIT_NAME + suffix)
            if dry_run:
                print("DRY-RUN: remove %s" % _ctx_compat.short_path(fp))
            elif os.path.exists(fp):
                os.unlink(fp)
                print("removed %s" % _ctx_compat.short_path(fp))
        if dry_run or shutil.which("systemctl"):
            _run(["systemctl", "--user", "daemon-reload"], dry_run=dry_run)
        return 0
    if p == "launchd":
        fp = os.path.join(_ctx_compat.home_dir(), "Library", "LaunchAgents", LAUNCHD_LABEL + ".plist")
        _run(["launchctl", "unload", fp], dry_run=dry_run)
        if dry_run:
            print("DRY-RUN: remove %s" % _ctx_compat.short_path(fp))
        elif os.path.exists(fp):
            os.unlink(fp)
            print("removed %s" % _ctx_compat.short_path(fp))
        return 0
    if p == "taskscheduler":
        rc, _, err = _run(taskscheduler_cmd(60, "uninstall"), dry_run=dry_run)
        if rc != 0:
            sys.stderr.write("z-sync: schtasks failed: %s\n" % err.strip())
            return rc
        return 0
    raise ValueError("unknown platform: %s" % p)


def status(tick_sec, plat="auto"):
    p = detect_platform() if plat == "auto" else plat
    if p == "cron":
        print("platform: cron")
        print("line: " + cron_line(tick_sec))
        return 0
    if p == "systemd":
        base = os.path.join(_ctx_compat.home_dir(), ".config", "systemd", "user")
        exists = os.path.isfile(os.path.join(base, UNIT_NAME + ".timer"))
        print("platform: systemd (%s)" % ("installed" if exists else "not installed"))
        if exists and shutil.which("systemctl"):
            rc, out, _ = _run([
                "systemctl", "--user", "show",
                "-p", "ActiveState", "-p", "SubState",
                UNIT_NAME + ".timer",
            ])
            props = {}
            if rc == 0:
                for line in out.splitlines():
                    if "=" in line:
                        k, v = line.split("=", 1)
                        props[k] = v.strip()
            state = props.get("ActiveState") or "unknown"
            sub = props.get("SubState")
            print("active: %s (%s)" % (state, sub) if sub else "active: " + state)
            if state == "active" and sub == "elapsed":
                print("next: n/a (run `systemctl --user start %s.service` to re-arm)" % UNIT_NAME)
        return 0
    if p == "launchd":
        fp = os.path.join(_ctx_compat.home_dir(), "Library", "LaunchAgents", LAUNCHD_LABEL + ".plist")
        print("platform: launchd (%s)" % ("installed" if os.path.isfile(fp) else "not installed"))
        return 0
    if p == "taskscheduler":
        rc, out, _ = _run(taskscheduler_cmd(tick_sec, "status"))
        print("platform: taskscheduler (%s)" % ("installed" if rc == 0 else "not installed"))
        if rc == 0 and out.strip():
            print(out.strip().splitlines()[0])
        return 0
    raise ValueError("unknown platform: %s" % p)
