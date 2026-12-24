"""Shared test helpers: load the collector (a file without .py) as a module."""

import importlib.machinery
import importlib.util
import os

SRC = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")


def load_collector():
    path = os.path.join(SRC, "server-status")
    loader = importlib.machinery.SourceFileLoader("server_status", path)
    spec = importlib.util.spec_from_loader("server_status", loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


# --- helpers for the unit tests (fake trees, fake commands) ---------------------------------------

import datetime  # noqa: E402
import shutil  # noqa: E402
import tempfile  # noqa: E402
import unittest  # noqa: E402

SETTINGS_TEXT = """
POWER_GPU_IDLE_W=5 POWER_GPU_MAX_W=75 POWER_HDD_ASLEEP_W=1 POWER_HDD_IDLE_W=4 POWER_HDD_BUSY_W=6
POWER_REST_W=18 POWER_PSU_EFFICIENCY=0.85 CPU_TEMP_WARN=75 CPU_TEMP_CRIT=85 GPU_TEMP_WARN=75
GPU_TEMP_CRIT=85 CPU_LOAD_WARN=90 CPU_LOAD_WARN_AFTER_S=60 RAM_WARN=85 RAM_CRIT=95 SWAP_WARN=50
SWAP_CRIT=75 FREE_WARN=15 FREE_CRIT=5 BACKUP_WARN_H=26 BACKUP_CRIT_H=50 DISK_HEALTH_WARN_H=26
UNCLEAN_SHOW_DAYS=7 FAST_S=5 MEDIUM_S=60 SLOW_S=3600 HDD_TEMP_WARN=50 HDD_TEMP_CRIT=55
SSD_TEMP_WARN=60 SSD_TEMP_CRIT=70 FAN_CHIP=it8686 NET_TOTAL=eno1 NET_TAILSCALE=tailscale0
BACKUP_UNIT=server-backup.service DISK_HEALTH_UNIT=disk-health.service
"""


def make_settings(**override):
    """Settings as load_settings gives them (strings), with the example's values."""
    s = dict(pair.split("=", 1) for pair in SETTINGS_TEXT.split())
    s["disks"] = []
    s["fans"] = [{"n": 1, "label": "CPU"}, {"n": 2, "label": "System 1"}, {"n": 3, "label": "System 2"}]
    s["filesystems"] = [{"path": "/", "label": "/"}]
    s.update(override)
    return s


def write(path, text=""):
    """Write a text file, making its folders."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)
    return path


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def hwmon(sys_dir, index, name, **files):
    """SYS/class/hwmon/hwmonN with a name file and more files (temp1_input="31000")."""
    base = os.path.join(sys_dir, "class", "hwmon", f"hwmon{index}")
    write(os.path.join(base, "name"), name + "\n")
    for fname, content in files.items():
        write(os.path.join(base, fname), str(content) + "\n")
    return base


def utc(year, month, day, hour=12):
    return datetime.datetime(year, month, day, hour, tzinfo=datetime.timezone.utc).timestamp()


class Sandbox(unittest.TestCase):
    """Fake SYS / PROC / RUN / state folders in a temp dir, and a folder of fake commands first on
    PATH. Subclasses set `ss` (the loaded module)."""

    ss = None

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.sysdir, self.procdir, self.rundir, self.state, self.bindir = (
            os.path.join(self.tmp, d) for d in ("sys", "proc", "run", "state", "bin"))
        for d in (self.sysdir, self.procdir, self.rundir, self.state, self.bindir):
            os.makedirs(d)
        for name, value in (("SYS", self.sysdir), ("PROC", self.procdir), ("RUN", self.rundir)):
            self.addCleanup(setattr, self.ss, name, getattr(self.ss, name))
            setattr(self.ss, name, value)
        old_path = os.environ.get("PATH", "")
        self.addCleanup(os.environ.__setitem__, "PATH", old_path)
        os.environ["PATH"] = self.bindir + os.pathsep + old_path
        self.keyed = {}

    def proc(self, rel, text):
        return write(os.path.join(self.procdir, rel), text)

    def sys(self, rel, text):
        return write(os.path.join(self.sysdir, rel), text)

    def fake(self, name, body):
        """An executable `name` on PATH running the shell script body; its arguments are appended
        to <name>.args, one line per call."""
        path = os.path.join(self.bindir, name)
        write(path, f'#!/bin/sh\nprintf "%s\\n" "$*" >> "{path}.args"\n{body}\n')
        os.chmod(path, 0o755)

    def fake_out(self, name, out="", code=0):
        """A command printing `out` (exactly) and exiting with `code`."""
        self.fake(name, f'cat "{self.bindir}/{name}.out"\nexit {code}')
        write(os.path.join(self.bindir, name + ".out"), out)

    def fake_keyed(self, name, first=False):
        """A command whose answer depends on its last (or first) argument: set with
        set_keyed(name, key, out, code). A key is the argument with "/" replaced by "_". No answer: exit 1."""
        d = os.path.join(self.tmp, "keyed-" + name)
        os.makedirs(d, exist_ok=True)
        pick = '$1' if first else '"$last"'
        self.fake(name, f'for last; do :; done\nkey=$(printf %s {pick} | tr / _)\n'
                        f'[ -f "{d}/$key.out" ] || exit 1\ncat "{d}/$key.out"\n'
                        f'exit "$(cat "{d}/$key.code")"')
        self.keyed[name] = d

    def set_keyed(self, name, key, out="", code=0):
        key = key.replace("/", "_")
        write(os.path.join(self.keyed[name], key + ".out"), out)
        write(os.path.join(self.keyed[name], key + ".code"), str(code))

    def args(self, name):
        path = os.path.join(self.bindir, name + ".args")
        return read(path).splitlines() if os.path.exists(path) else []
