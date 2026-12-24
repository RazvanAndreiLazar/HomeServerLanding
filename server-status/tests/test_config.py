"""Settings: server-status.env and what it takes from disk-health.env."""

import os
import tempfile
import unittest

from helpers import SRC, load_collector

ss = load_collector()

DISK_HEALTH_ENV = """
# comment
DISKS="
system  ssd  2  /dev/disk/by-id/ata-SSD
data    hdd  1  /dev/disk/by-id/ata-DATA
backup  hdd  3  /dev/disk/by-id/ata-BACKUP
"
HDD_TEMP_WARN=48
HDD_TEMP_CRIT='53'
"""


class ReadEnv(unittest.TestCase):
    def write(self, text):
        f = tempfile.NamedTemporaryFile("w", delete=False, suffix=".env")
        f.write(text)
        f.close()
        self.addCleanup(os.unlink, f.name)
        return f.name

    def test_quoting_and_comments(self):
        env = ss.read_env(self.write('A=1\nB="two words"\nC=\'x\'\n# D=4\nE=5 # note\nF="\nl1\nl2\n"\n'))
        self.assertEqual(env, {"A": "1", "B": "two words", "C": "x", "E": "5", "F": "\nl1\nl2\n"})

    def test_example_loads_with_disk_health(self):
        dh = self.write(DISK_HEALTH_ENV)
        with open(os.path.join(SRC, "server-status.env.example")) as f:
            example = f.read().replace("/etc/disk-health/disk-health.env", dh)
        s = ss.load_settings(self.write(example))
        self.assertEqual([d["label"] for d in s["disks"]], ["SSD", "Data", "Backup"])
        self.assertEqual(s["HDD_TEMP_WARN"], "48")
        self.assertEqual(s["HDD_TEMP_CRIT"], "53")
        self.assertEqual(s["SSD_TEMP_WARN"], "60")      # default when disk-health doesn't set it
        self.assertEqual([f["label"] for f in s["fans"]], ["CPU", "System 1", "System 2"])
        self.assertEqual([f["path"] for f in s["filesystems"]],
                         ["/", "/var", "/home", "/srv/data", "/srv/backup"])


class Levels(unittest.TestCase):
    def test_above_and_below(self):
        self.assertEqual(ss.level(74, 75, 85), "ok")
        self.assertEqual(ss.level(75, 75, 85), "warn")
        self.assertEqual(ss.level(90, 75, 85), "crit")
        self.assertEqual(ss.level(20, 15, 5, below=True), "ok")
        self.assertEqual(ss.level(8, 15, 5, below=True), "warn")
        self.assertEqual(ss.level(4, 15, 5, below=True), "crit")
        self.assertEqual(ss.level(None, 1, 2), "ok")

    def test_worst_and_counts(self):
        snap = {"a": {"level": "warn"}, "b": [{"level": "crit"}, {"level": "ok"}], "c": {"level": "warn"}}
        self.assertEqual(ss.worst_and_counts(snap), ("crit", {"warn": 2, "crit": 1}))


if __name__ == "__main__":
    unittest.main()
