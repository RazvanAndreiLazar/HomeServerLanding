"""Levels, worst/counts, command() and kernel_name()."""

import os
import unittest

from helpers import Sandbox, load_collector

ss = load_collector()


class Level(unittest.TestCase):
    def test_none_is_ok(self):
        self.assertEqual(ss.level(None, 50, 80), "ok")

    def test_high_is_bad_thresholds_are_inclusive(self):
        self.assertEqual([ss.level(v, 50, 80) for v in (49, 50, 79, 80, 99)],
                         ["ok", "warn", "warn", "crit", "crit"])

    def test_below_is_bad(self):
        self.assertEqual([ss.level(v, 15, 5, below=True) for v in (30, 15, 14, 5, 4)],
                         ["ok", "ok", "warn", "warn", "crit"])

    def test_only_warn_or_only_crit(self):
        self.assertEqual(ss.level(90, warn=50), "warn")
        self.assertEqual(ss.level(90, crit=80), "crit")
        self.assertEqual(ss.level(90), "ok")


class WorstAndCounts(unittest.TestCase):
    def test_all_ok(self):
        self.assertEqual(ss.worst_and_counts({"a": {"level": "ok"}}), ("ok", {"warn": 0, "crit": 0}))

    def test_counts_levels_anywhere_in_dicts_and_lists(self):
        snap = {"a": {"level": "warn"}, "rows": [{"x": {"level": "crit"}}, {"level": "warn"}],
                "deep": {"l1": {"l2": [{"level": "ok"}]}}}
        self.assertEqual(ss.worst_and_counts(snap), ("crit", {"warn": 2, "crit": 1}))

    def test_warn_only(self):
        self.assertEqual(ss.worst_and_counts({"rows": [{"level": "warn"}]}), ("warn", {"warn": 1, "crit": 0}))

    def test_problem_items_use_severity_and_are_not_counted(self):
        snap = {"containers": {"level": "crit", "problems": [{"name": "x", "problem": "stopped", "severity": "crit"}]}}
        self.assertEqual(ss.worst_and_counts(snap), ("crit", {"warn": 0, "crit": 1}))


class Command(Sandbox):
    ss = ss

    def test_exit_code_and_stdout(self):
        self.fake_out("tool", "hello\nworld\n", 0)
        self.assertEqual(ss.command(["tool"]), (0, "hello\nworld\n"))

    def test_nonzero_exit_keeps_output(self):
        self.fake_out("tool", "partial\n", 3)
        self.assertEqual(ss.command(["tool", "-x"]), (3, "partial\n"))
        self.assertEqual(self.args("tool"), ["-x"])

    def test_stderr_is_discarded(self):
        self.fake("tool", "echo oops >&2\necho fine")
        self.assertEqual(ss.command(["tool"]), (0, "fine\n"))

    def test_missing_program(self):
        self.assertEqual(ss.command(["no-such-program-xyz"]), (None, ""))

    def test_timeout(self):
        self.fake("slow", "exec sleep 5")
        self.assertEqual(ss.command(["slow"], timeout=0.3), (None, ""))


class KernelName(Sandbox):
    ss = ss

    def test_by_id_link_to_kernel_name(self):
        os.makedirs(os.path.join(self.tmp, "dev", "disk", "by-id"))
        open(os.path.join(self.tmp, "dev", "sda"), "w").close()
        link = os.path.join(self.tmp, "dev", "disk", "by-id", "ata-X")
        os.symlink("../../sda", link)
        self.assertEqual(ss.kernel_name(link), "sda")


if __name__ == "__main__":
    unittest.main()
