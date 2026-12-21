"""Slow tier: unit results, reboot-required, energy per day, the shutdown marker."""

import datetime
import json
import os

from helpers import Sandbox, load_collector, read, write

ss = load_collector()


class ReadUnitResult(Sandbox):
    ss = ss

    def test_result_and_time(self):
        self.fake_out("systemctl", "Result=success\nExecMainExitTimestamp=@1797048626\n")
        self.assertEqual(ss.read_unit_result("backup.service"), {"result": "success", "at": 1797048626})

    def test_asks_for_unix_timestamps_of_that_unit(self):
        self.fake_out("systemctl", "Result=success\nExecMainExitTimestamp=@1\n")
        ss.read_unit_result("backup.service")
        line = self.args("systemctl")[0]
        for part in ("show", "--timestamp=unix", "Result", "ExecMainExitTimestamp", "backup.service"):
            self.assertIn(part, line)

    def test_failed_result_and_other_line_order(self):
        self.fake_out("systemctl", "ExecMainExitTimestamp=@1797048626\nResult=exit-code\n")
        self.assertEqual(ss.read_unit_result("u"), {"result": "exit-code", "at": 1797048626})

    def test_not_run_since_boot(self):
        self.fake_out("systemctl", "Result=success\nExecMainExitTimestamp=\n")
        self.assertIsNone(ss.read_unit_result("u"))

    def test_systemctl_fails(self):
        self.fake_out("systemctl", "", 1)
        self.assertIsNone(ss.read_unit_result("u"))

    def test_systemctl_missing(self):
        self.assertIsNone(ss.read_unit_result("u"))


class ReadRebootRequired(Sandbox):
    ss = ss

    def test_not_required(self):
        self.assertEqual(ss.read_reboot_required(), {"required": False, "packages": []})

    def test_required_with_packages(self):
        write(os.path.join(self.rundir, "reboot-required"), "*** System restart required ***\n")
        write(os.path.join(self.rundir, "reboot-required.pkgs"), "linux-image-6.12\nlibc6\n")
        self.assertEqual(ss.read_reboot_required(), {"required": True, "packages": ["linux-image-6.12", "libc6"]})

    def test_required_without_pkgs_file(self):
        write(os.path.join(self.rundir, "reboot-required"), "")
        self.assertEqual(ss.read_reboot_required(), {"required": True, "packages": []})


class EnergyFile(Sandbox):
    ss = ss

    def test_load_missing_file(self):
        e = ss.Energy(self.state)
        e.load()
        self.assertEqual(e.days, {})

    def test_load_skips_bad_lines(self):
        write(os.path.join(self.state, "energy"), "2026-01-01 1.5\nnonsense\n2026-01-02 abc\n\n2026-01-03 0.25\n")
        e = ss.Energy(self.state)
        e.load()
        self.assertEqual(e.days, {"2026-01-01": 1.5, "2026-01-03": 0.25})

    def test_save_sorted_four_decimals(self):
        e = ss.Energy(self.state)
        e.days = {"2026-01-02": 0.123456, "2026-01-01": 2.0}
        e.save()
        self.assertEqual(read(os.path.join(self.state, "energy")), "2026-01-01 2.0000\n2026-01-02 0.1235\n")

    def test_save_leaves_no_temporary_file(self):
        e = ss.Energy(self.state)
        e.days = {"2026-01-01": 1.0}
        e.save()
        self.assertEqual(os.listdir(self.state), ["energy"])

    def test_save_then_load(self):
        e = ss.Energy(self.state)
        e.days = {"2026-03-04": 1.25}
        e.save()
        again = ss.Energy(self.state)
        again.load()
        self.assertEqual(again.days, {"2026-03-04": 1.25})


class EnergyAdd(Sandbox):
    ss = ss

    def test_watts_times_seconds_as_kwh(self):
        e = ss.Energy(self.state)
        e.add(1000, 3600, "2026-01-01")
        self.assertAlmostEqual(e.days["2026-01-01"], 1.0)

    def test_adds_up_per_day(self):
        e = ss.Energy(self.state)
        e.add(100, 36000, "2026-01-01")
        e.add(100, 36000, "2026-01-01")
        e.add(50, 3600, "2026-01-02")
        self.assertAlmostEqual(e.days["2026-01-01"], 2.0)
        self.assertAlmostEqual(e.days["2026-01-02"], 0.05)


class EnergyTotals(Sandbox):
    ss = ss
    TODAY = datetime.date(2026, 5, 20)

    def energy(self, days):
        e = ss.Energy(self.state)
        e.days = days
        return e

    def test_sums_and_rounding(self):
        e = self.energy({"2025-12-31": 100.0, "2026-01-10": 300.0, "2026-05-01": 11.44, "2026-05-20": 0.987})
        t = e.totals(self.TODAY)
        self.assertEqual(t["today_kwh"], 0.99)
        self.assertEqual(t["month_kwh"], 12.4)       # 11.44 + 0.987 = 12.427
        self.assertEqual(t["year_kwh"], 312)         # 300 + 11.44 + 0.987 = 312.427
        self.assertIsInstance(t["year_kwh"], int)
        self.assertEqual(t["counting_since"], "2025-12-31")

    def test_nothing_today(self):
        t = self.energy({"2026-05-19": 3.0}).totals(self.TODAY)
        self.assertEqual((t["today_kwh"], t["month_kwh"], t["year_kwh"]), (0, 3.0, 3))

    def test_empty_counts_since_today(self):
        t = self.energy({}).totals(self.TODAY)
        self.assertEqual(t, {"today_kwh": 0, "month_kwh": 0, "year_kwh": 0, "counting_since": "2026-05-20"})

    def test_counting_since_is_the_first_day(self):
        t = self.energy({"2026-03-02": 1.0, "2026-02-01": 1.0, "2026-04-01": 1.0}).totals(self.TODAY)
        self.assertEqual(t["counting_since"], "2026-02-01")


class MarkBoot(Sandbox):
    ss = ss
    NOW = 2000000
    UPTIME = 300       # boot = 1999700

    def marker(self, text):
        write(os.path.join(self.state, "marker"), text)

    def last_shutdown(self):
        return json.loads(read(os.path.join(self.state, "last-shutdown")))

    def boot(self, **kw):
        return ss.mark_boot(self.state, now=self.NOW, uptime_s=self.UPTIME, **kw)

    def test_after_a_clean_shutdown(self):
        self.marker("clean 1999000\n")
        self.assertEqual(self.boot(), 0)
        self.assertEqual(self.last_shutdown(), {"clean": True, "at": 1999000, "down_s": 700})

    def test_after_a_crash(self):
        self.marker("running 1990000\n")
        self.boot()
        self.assertEqual(self.last_shutdown(), {"clean": False, "at": 1990000, "down_s": 9700})

    def test_crash_uses_the_alive_time_when_newer(self):
        self.marker("running 1990000\n")
        write(os.path.join(self.state, "alive"), "1995000\n")
        self.boot()
        self.assertEqual(self.last_shutdown(), {"clean": False, "at": 1995000, "down_s": 4700})

    def test_crash_ignores_an_older_alive_time(self):
        self.marker("running 1990000\n")
        write(os.path.join(self.state, "alive"), "1980000\n")
        self.boot()
        self.assertEqual(self.last_shutdown()["at"], 1990000)

    def test_first_install(self):
        self.boot()
        self.assertEqual(self.last_shutdown(), {"clean": None, "at": None, "down_s": None})

    def test_down_s_never_below_zero(self):
        self.marker("clean 1999900\n")   # after the computed boot time (clock jump)
        self.boot()
        self.assertEqual(self.last_shutdown()["down_s"], 0)

    def test_down_s_is_an_int(self):
        self.marker("clean 1999000\n")
        ss.mark_boot(self.state, now=self.NOW, uptime_s=300.7)
        self.assertIsInstance(self.last_shutdown()["down_s"], int)

    def test_writes_the_running_marker(self):
        self.marker("clean 1999000\n")
        self.boot()
        self.assertEqual(read(os.path.join(self.state, "marker")).split(), ["running", str(self.NOW)])

    def test_uptime_defaults_to_proc_uptime(self):
        self.proc("uptime", "300.00 1000.00\n")
        self.marker("clean 1999000\n")
        ss.mark_boot(self.state, now=self.NOW)
        self.assertEqual(self.last_shutdown()["down_s"], 700)


class MarkClean(Sandbox):
    ss = ss

    def test_writes_the_clean_marker(self):
        self.assertEqual(ss.mark_clean(self.state, now=1234), 0)
        self.assertEqual(read(os.path.join(self.state, "marker")).split(), ["clean", "1234"])

    def test_then_boot_sees_a_clean_shutdown(self):
        ss.mark_clean(self.state, now=1000)
        ss.mark_boot(self.state, now=1100, uptime_s=40)
        got = json.loads(read(os.path.join(self.state, "last-shutdown")))
        self.assertEqual(got, {"clean": True, "at": 1000, "down_s": 60})
