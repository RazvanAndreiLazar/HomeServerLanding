"""Collector end to end: fake /proc and /sys, fake commands, a fake GPU, a fixed wall clock."""

import json
import os

from helpers import SRC, Sandbox, hwmon, load_collector, make_settings, read, utc, write

ss = load_collector()

WALL = utc(2026, 12, 19)
HOUR = 3600
EXAMPLE = os.path.join(SRC, "status.example.json")


class FakeGpu:
    def __init__(self, line=None):
        self.line = line

    def latest(self, now):
        return self.line


def row(snap, id_):
    return next(r for r in snap["hardware"] if r["id"] == id_)


def val(x):
    """The value of {"v": ..} or of a bare value; None for a null."""
    return x["v"] if isinstance(x, dict) else x


def btrfs_usage(free, size):
    return f"Overall:\n    Device size:\t{size}\n    Free (estimated):\t{free}\t(min: {free})\n"


def container(name, status="running", restart="no"):
    return {"Name": "/" + name, "State": {"Status": status}, "HostConfig": {"RestartPolicy": {"Name": restart}}}


class Rig(Sandbox):
    """A healthy server: every value ok. Tests change what they care about."""

    ss = ss

    def setUp(self):
        super().setUp()
        dev = os.path.join(self.tmp, "dev")
        os.makedirs(os.path.join(dev, "disk", "by-id"))
        disks = []
        for id_, kind, kname, label in (("system", "ssd", "sda", "SSD"), ("data", "hdd", "sdb", "Data"),
                                        ("backup", "hdd", "sdc", "Backup")):
            write(os.path.join(dev, kname))
            os.symlink(f"../../{kname}", os.path.join(dev, "disk", "by-id", "ata-" + label.upper()))
            disks.append({"id": id_, "kind": kind, "label": label,
                          "dev": os.path.join(dev, "disk", "by-id", "ata-" + label.upper())})
        self.fs = [("/", "/"), ("/var", "/var"), ("/home", "/home"), ("/srv/data", "Data"), ("/srv/backup", "Backup")]
        self.settings = make_settings(
            disks=disks, filesystems=[{"path": p, "label": lb} for p, lb in self.fs],
            fans=[{"n": 1, "label": "CPU"}, {"n": 2, "label": "System 1"}, {"n": 3, "label": "System 2"}])
        # /proc and /sys
        self.cpu(0, 1000)
        self.mem()
        self.disks(0, 0)
        self.net(0, 0, 0, 0)
        self.proc("uptime", "99141.52 380000.11\n")
        self.proc("mounts", "".join(f"/dev/x{i} {p} btrfs rw 0 0\n" for i, (p, _) in enumerate(self.fs)))
        hwmon(self.sysdir, 0, "coretemp", temp1_input=31000)
        hwmon(self.sysdir, 1, "it8686_30040607", fan1_input=1205, pwm1_enable=2, fan2_input=1019,
              pwm2_enable=2, fan3_input=1015, pwm3_enable=2)
        # commands
        self.fake_keyed("smartctl")
        self.smart("ata-SSD", 36)
        self.smart("ata-DATA", 38)
        self.smart("ata-BACKUP", None)
        self.fake_keyed("btrfs")
        for p, _ in self.fs:
            self.set_keyed("btrfs", p, btrfs_usage(2000, 10000))
        self.docker(container("a"), container("b"))
        self.fake_keyed("systemctl")
        self.unit("server-backup.service", "success", WALL - 3 * HOUR)
        self.unit("disk-health.service", "success", WALL - 3 * HOUR)
        # the collector
        self.gpu = FakeGpu({"temp_c": 29, "load_pct": 0, "pstate": "P8"})
        self.c = self.collector()

    def collector(self):
        c = ss.Collector(self.settings, gpu=self.gpu, state_dir=self.state)
        c.wall = lambda: WALL
        return c

    # --- the fake machine
    def cpu(self, busy, idle):
        self.proc("stat", f"cpu  {busy} 0 0 {idle} 0 0 0 0 0 0\ncpu0 {busy} 0 0 {idle} 0 0 0 0 0 0\nctxt 1\n")

    def mem(self, total=1000000, available=400000, swap_total=0, swap_free=0):
        self.proc("meminfo", f"MemTotal: {total} kB\nMemFree: 1 kB\nMemAvailable: {available} kB\n"
                             f"SwapTotal: {swap_total} kB\nSwapFree: {swap_free} kB\n")

    def disks(self, sda_r, sda_w, sdb_r=0, sdb_w=0, sdc_r=0, sdc_w=0):
        self.proc("diskstats", f"   8  0 sda 1 0 {sda_r} 1 1 0 {sda_w} 1 0 1 1\n"
                               f"   8 16 sdb 1 0 {sdb_r} 1 1 0 {sdb_w} 1 0 1 1\n"
                               f"   8 32 sdc 1 0 {sdc_r} 1 1 0 {sdc_w} 1 0 1 1\n")

    def net(self, eno_rx, eno_tx, ts_rx, ts_tx):
        self.proc("net/dev", "Inter-|   Receive |  Transmit\n face |bytes ...\n"
                             f"  eno1: {eno_rx} 1 0 0 0 0 0 0 {eno_tx} 1 0 0 0 0 0 0\n"
                             f"tailscale0: {ts_rx} 1 0 0 0 0 0 0 {ts_tx} 1 0 0 0 0 0 0\n")

    def rapl(self, uj, max_uj=262143328850):
        self.sys("class/powercap/intel-rapl:0/energy_uj", f"{uj}\n")
        self.sys("class/powercap/intel-rapl:0/max_energy_range_uj", f"{max_uj}\n")

    def cpu_temp(self, c):
        self.sys("class/hwmon/hwmon0/temp1_input", f"{int(c * 1000)}\n")

    def smart(self, dev, temp, code=0):
        out = "" if temp is None else json.dumps({"temperature": {"current": temp}})
        dev = os.path.join(self.tmp, "dev", "disk", "by-id", dev)
        self.set_keyed("smartctl", dev, out, 3 if temp is None and code == 0 else code)

    def docker(self, *containers):
        self.fake_keyed("docker", first=True)
        self.set_keyed("docker", "ps", "".join(f"id{i}\n" for i, _ in enumerate(containers)))
        self.set_keyed("docker", "inspect", json.dumps(list(containers)))

    def unit(self, name, result, at):
        stamp = "" if at is None else f"@{int(at)}"
        self.set_keyed("systemctl", name, f"Result={result}\nExecMainExitTimestamp={stamp}\n")

    # --- running it
    def two_rounds(self, dt=5):
        self.c.fast(0)
        return self.c.fast(dt)

    def everything(self):
        self.c.slow(0)
        self.c.medium(0)
        self.c.fast(0)
        self.c.fast(5)
        return self.c.snapshot(5)


class FastRates(Rig):
    def test_first_round_has_no_rates(self):
        self.c.fast(0)
        snap = self.c.snapshot(0)
        self.assertIsNone(val(row(snap, "cpu")["load_pct"]))
        self.assertIsNone(row(snap, "system")["read_mbs"])
        self.assertIsNone(snap["network"][0]["down_mbit"])
        self.assertIsNone(snap["power"]["now_w"])

    def test_first_round_has_the_plain_readings(self):
        self.c.fast(0)
        snap = self.c.snapshot(0)
        self.assertEqual(val(row(snap, "cpu")["temp_c"]), 31)
        self.assertEqual(val(row(snap, "gpu")["temp_c"]), 29)
        self.assertEqual(snap["fans"][0]["rpm"], 1205)
        self.assertEqual(snap["memory"]["ram"]["used_pct"], 60)

    def test_cpu_load(self):
        self.c.fast(0)
        self.cpu(50, 1050)
        self.c.fast(5)
        self.assertEqual(val(row(self.c.snapshot(5), "cpu")["load_pct"]), 50)

    def test_disk_mb_per_s_one_decimal(self):
        self.c.fast(0)
        self.disks(100000, 50000, 0, 0, 20000, 0)    # sectors of 512 bytes in 5 s
        self.c.fast(5)
        snap = self.c.snapshot(5)
        self.assertEqual((row(snap, "system")["read_mbs"], row(snap, "system")["write_mbs"]), (10.2, 5.1))
        self.assertEqual((row(snap, "data")["read_mbs"], row(snap, "data")["write_mbs"]), (0.0, 0.0))
        self.assertEqual(row(snap, "backup")["read_mbs"], 2.0)

    def test_network_mbit_per_s_one_decimal(self):
        self.c.fast(0)
        self.net(1562500, 312500, 625000, 0)
        self.c.fast(5)
        net = {n["label"]: n for n in self.c.snapshot(5)["network"]}
        self.assertEqual((net["Total"]["down_mbit"], net["Total"]["up_mbit"]), (2.5, 0.5))
        self.assertEqual((net["Tailscale"]["down_mbit"], net["Tailscale"]["up_mbit"]), (1.0, 0.0))

    def test_interface_not_found_is_left_out(self):
        self.settings["NET_TAILSCALE"] = "nonexistent0"
        self.c = self.collector()
        self.two_rounds()
        self.assertEqual([n["label"] for n in self.c.snapshot(5)["network"]], ["Total"])

    def test_memory(self):
        self.mem(total=1000000, available=400000, swap_total=1000, swap_free=400)
        self.c.fast(0)
        mem = self.c.snapshot(0)["memory"]
        self.assertEqual((mem["ram"]["used_b"], mem["ram"]["total_b"], mem["ram"]["used_pct"]),
                         (600000 * 1024, 1000000 * 1024, 60))
        self.assertEqual((mem["swap"]["used_b"], mem["swap"]["used_pct"]), (600 * 1024, 60))

    def test_no_swap_is_zero_percent(self):
        self.c.fast(0)
        swap = self.c.snapshot(0)["memory"]["swap"]
        self.assertEqual((swap["used_pct"], swap["level"]), (0, "ok"))

    def test_uptime(self):
        self.c.fast(0)
        self.assertAlmostEqual(self.c.snapshot(0)["system"]["uptime_s"], 99141.52, delta=1)


class FastPower(Rig):
    def setUp(self):
        super().setUp()
        self.c.medium(0)     # both HDDs asleep (backup) / awake (data): see below
        self.smart("ata-DATA", None)
        self.c.medium(0)     # both HDDs asleep now

    def test_cpu_watts_from_rapl(self):
        self.rapl(1000000000)
        self.c.fast(0)
        self.rapl(1050000000)                 # +50 J in 5 s = 10 W
        self.c.fast(5)
        # (10 + 5 GPU idle + 1 + 1 HDDs asleep + 18) / 0.85
        self.assertAlmostEqual(self.c.snapshot(5)["power"]["now_w"], 41, delta=1)

    def test_rapl_counter_wrap(self):
        self.rapl(990000000, 1000000000)
        self.c.fast(0)
        self.rapl(40000000, 1000000000)       # wrapped once: +50 J
        self.c.fast(5)
        self.assertAlmostEqual(self.c.snapshot(5)["power"]["now_w"], 41, delta=1)

    def test_no_rapl_no_power(self):
        self.two_rounds()
        self.assertIsNone(self.c.snapshot(5)["power"]["now_w"])

    def test_busy_disk_raises_the_estimate(self):
        self.smart("ata-DATA", 38)
        self.c.medium(0)                      # data is awake now (backup still asleep)
        self.rapl(0)
        self.c.fast(0)
        self.rapl(50000000)
        self.disks(0, 0, 1000, 0)             # the HDD "data" did something
        self.c.fast(5)
        self.assertAlmostEqual(self.c.snapshot(5)["power"]["now_w"], (10 + 5 + 6 + 1 + 18) / 0.85, delta=1)

    def test_energy_is_added_up_and_saved_at_stop(self):
        self.rapl(0)
        self.c.fast(0)
        self.rapl(36000000000)                # 10 W for an hour
        self.c.fast(3600)
        self.c.stop()
        line = read(os.path.join(self.state, "energy")).split()
        self.assertEqual(line[0], "2026-12-19")
        self.assertAlmostEqual(float(line[1]), 41 * 3600 / 3.6e6, delta=0.003)
        self.assertEqual(self.c.snapshot(3600)["power"]["counting_since"], "2026-12-19")
        self.assertAlmostEqual(self.c.snapshot(3600)["power"]["today_kwh"], 0.04, delta=0.01)

    def test_energy_of_earlier_days_is_loaded(self):
        write(os.path.join(self.state, "energy"), "2026-01-01 100.0000\n")
        self.c = self.collector()
        self.c.fast(0)
        power = self.c.snapshot(0)["power"]
        self.assertEqual((power["counting_since"], power["year_kwh"]), ("2026-01-01", 100))


class Levels(Rig):
    def test_cpu_and_gpu_temperature(self):
        for temp, level in ((70, "ok"), (75, "warn"), (84, "warn"), (85, "crit"), (95, "crit")):
            with self.subTest(temp=temp):
                self.cpu_temp(temp)
                self.gpu.line = {"temp_c": temp, "load_pct": 0, "pstate": "P0"}
                self.c.fast(0)
                hw = self.c.snapshot(0)["hardware"]
                self.assertEqual(row({"hardware": hw}, "cpu")["temp_c"]["level"], level)
                self.assertEqual(row({"hardware": hw}, "gpu")["temp_c"]["level"], level)

    def test_gpu_load_is_always_ok(self):
        self.gpu.line = {"temp_c": 40, "load_pct": 100, "pstate": "P0"}
        self.c.fast(0)
        self.assertEqual(row(self.c.snapshot(0), "gpu")["load_pct"], {"v": 100, "level": "ok"})

    def test_no_gpu_reading(self):
        self.gpu.line = None
        self.c.fast(0)
        gpu = row(self.c.snapshot(0), "gpu")
        self.assertIsNone(val(gpu["temp_c"]))
        self.assertIsNone(val(gpu["load_pct"]))

    def test_ram_levels(self):
        for available, level in ((400000, "ok"), (140000, "warn"), (40000, "crit")):
            with self.subTest(available=available):
                self.mem(available=available)
                self.c.fast(0)
                self.assertEqual(self.c.snapshot(0)["memory"]["ram"]["level"], level)

    def test_swap_levels(self):
        for free, level in ((900, "ok"), (400, "warn"), (100, "crit")):
            with self.subTest(free=free):
                self.mem(swap_total=1000, swap_free=free)
                self.c.fast(0)
                self.assertEqual(self.c.snapshot(0)["memory"]["swap"]["level"], level)

    def test_zero_rpm_fan_is_critical(self):
        self.sys("class/hwmon/hwmon1/fan2_input", "0\n")
        self.c.fast(0)
        fans = self.c.snapshot(0)["fans"]
        self.assertEqual([f["level"] for f in fans], ["ok", "crit", "ok"])
        self.assertEqual([f["label"] for f in fans], ["CPU", "System 1", "System 2"])


class CpuLoadHigh(Rig):
    busy = total = 0

    def rounds(self, times, busy_per_100=95):
        for t in times:
            self.busy += busy_per_100
            self.total += 100
            self.cpu(self.busy, 1000 + self.total - self.busy)
            self.c.fast(t)
        return row(self.c.snapshot(times[-1]), "cpu")["load_pct"]

    def test_warn_only_after_the_set_time(self):
        self.cpu(0, 1000)
        self.c.fast(0)
        early = self.rounds([5, 10, 40])
        self.assertEqual((early["v"], early["level"]), (95, "ok"))
        self.assertTrue(30 <= early["high_for_s"] <= 40, early)
        late = self.rounds([100])
        self.assertEqual(late["level"], "warn")
        self.assertTrue(late["high_for_s"] >= 60, late)

    def test_dropping_below_resets(self):
        self.cpu(0, 1000)
        self.c.fast(0)
        self.rounds([5, 100])
        low = self.rounds([105], busy_per_100=10)
        self.assertEqual((low["level"], low["high_for_s"]), ("ok", 0))

    def test_exactly_at_the_limit_counts_as_high(self):
        self.cpu(0, 1000)
        self.c.fast(0)
        self.rounds([5])
        self.assertGreater(self.rounds([200], busy_per_100=90)["high_for_s"], 0)


class MediumDisks(Rig):
    def test_disk_rows_in_settings_order(self):
        self.c.medium(0)
        snap = self.c.snapshot(0)
        self.assertEqual([r["id"] for r in snap["hardware"]], ["cpu", "gpu", "system", "data", "backup"])
        self.assertEqual([r["label"] for r in snap["hardware"][2:]], ["SSD", "Data", "Backup"])

    def test_awake_and_asleep(self):
        self.c.medium(0)
        snap = self.c.snapshot(0)
        self.assertEqual((row(snap, "system")["asleep"], val(row(snap, "system")["temp_c"])), (False, 36))
        backup = row(snap, "backup")
        self.assertEqual((backup["asleep"], backup["temp_c"]), (True, None))

    def test_temperature_levels_depend_on_the_kind(self):
        self.smart("ata-SSD", 52)
        self.smart("ata-DATA", 52)
        self.c.medium(0)
        snap = self.c.snapshot(0)
        self.assertEqual(row(snap, "system")["temp_c"]["level"], "ok")
        self.assertEqual(row(snap, "data")["temp_c"]["level"], "warn")

    def test_critical_temperatures(self):
        self.smart("ata-SSD", 70)
        self.smart("ata-DATA", 55)
        self.c.medium(0)
        snap = self.c.snapshot(0)
        self.assertEqual(row(snap, "system")["temp_c"]["level"], "crit")
        self.assertEqual(row(snap, "data")["temp_c"]["level"], "crit")

    def test_unreadable_disk_is_null_not_a_crash(self):
        self.smart("ata-DATA", 40, code=1)
        self.c.medium(0)
        data = row(self.c.snapshot(0), "data")
        self.assertIsNone(val(data["temp_c"]))


class MediumFilesystems(Rig):
    def test_rows_free_pct_and_levels(self):
        self.set_keyed("btrfs", "/", btrfs_usage(2000, 10000))        # 20 % ok
        self.set_keyed("btrfs", "/var", btrfs_usage(1000, 10000))     # 10 % warn
        self.set_keyed("btrfs", "/home", btrfs_usage(300, 10000))     # 3 % crit
        self.set_keyed("btrfs", "/srv/data", btrfs_usage(555, 1000))  # 55.5 -> rounded int
        self.set_keyed("btrfs", "/srv/backup", "", 1)                 # unreadable
        self.c.medium(0)
        fs = self.c.snapshot(0)["filesystems"]
        self.assertEqual([f["path"] for f in fs], ["/", "/var", "/home", "/srv/data", "/srv/backup"])
        self.assertEqual([f["label"] for f in fs], ["/", "/var", "/home", "Data", "Backup"])
        self.assertEqual([f["free_pct"] for f in fs[:3]], [20, 10, 3])
        self.assertEqual([f["level"] for f in fs], ["ok", "warn", "crit", "ok", "ok"])
        self.assertIn(fs[3]["free_pct"], (55, 56))
        self.assertEqual((fs[0]["free_b"], fs[0]["size_b"]), (2000, 10000))
        self.assertEqual((fs[4]["free_pct"], fs[4]["free_b"], fs[4]["size_b"]), (None, None, None))


class MediumContainers(Rig):
    def test_containers(self):
        self.docker(container("a"), container("b", "exited", "always"))
        self.c.medium(0)
        got = self.c.snapshot(0)["containers"]
        self.assertEqual((got["running"], got["total"], got["level"]), (1, 2, "crit"))
        self.assertEqual(got["problems"], [{"name": "b", "problem": "stopped", "severity": "crit"}])

    def test_docker_fails(self):
        self.set_keyed("docker", "ps", "", 1)
        self.c.medium(0)
        self.assertIsNone(self.c.snapshot(0)["containers"])


class SlowBackupAndDiskHealth(Rig):
    def backup(self, result="success", age_h=3):
        self.forget()
        self.unit("server-backup.service", result, WALL - age_h * HOUR)
        self.c.slow(0)
        return self.c.snapshot(0)["backup"]

    def forget(self):
        path = os.path.join(self.state, "units")
        if os.path.exists(path):
            os.unlink(path)

    def health(self, result="success", age_h=3):
        self.forget()
        self.unit("disk-health.service", result, WALL - age_h * HOUR)
        self.c.slow(0)
        return self.c.snapshot(0)["disk_health"]

    def test_fresh_success(self):
        self.assertEqual(self.backup(), {"at": WALL - 3 * HOUR, "result": "success", "level": "ok"})
        self.assertEqual(self.health()["level"], "ok")

    def test_backup_age_levels(self):
        self.assertEqual([self.backup(age_h=h)["level"] for h in (25, 27, 49, 51)],
                         ["ok", "warn", "warn", "crit"])

    def test_backup_failed_is_critical(self):
        self.assertEqual(self.backup("exit-code")["level"], "crit")

    def test_backup_never_seen_is_critical(self):
        self.unit("server-backup.service", "success", None)
        self.c.slow(0)
        got = self.c.snapshot(0)["backup"]
        self.assertEqual((got["at"], got["level"]), (None, "crit"))

    def test_disk_health_age_levels(self):
        self.assertEqual([self.health(age_h=h)["level"] for h in (25, 27, 100)], ["ok", "warn", "warn"])

    def test_disk_health_failed_is_critical(self):
        self.assertEqual(self.health("failed")["level"], "crit")

    def test_disk_health_never_seen_is_a_warning(self):
        self.unit("disk-health.service", "success", None)
        self.c.slow(0)
        got = self.c.snapshot(0)["disk_health"]
        self.assertEqual((got["at"], got["level"]), (None, "warn"))

    def test_last_result_is_saved_and_survives_a_reboot(self):
        self.c.slow(0)
        saved = json.loads(read(os.path.join(self.state, "units")))
        self.assertEqual(saved["backup"], {"result": "success", "at": int(WALL - 3 * HOUR)})
        self.assertEqual(saved["disk_health"]["result"], "success")
        # "reboot": systemd forgot both units
        self.unit("server-backup.service", "success", None)
        self.unit("disk-health.service", "success", None)
        again = self.collector()
        again.slow(0)
        snap = again.snapshot(0)
        self.assertEqual((snap["backup"]["at"], snap["backup"]["result"], snap["backup"]["level"]),
                         (WALL - 3 * HOUR, "success", "ok"))
        self.assertEqual((snap["disk_health"]["at"], snap["disk_health"]["level"]), (WALL - 3 * HOUR, "ok"))

    def test_fallback_when_systemctl_fails(self):
        write(os.path.join(self.state, "units"), json.dumps(
            {"backup": {"result": "success", "at": int(WALL - 2 * HOUR)},
             "disk_health": {"result": "success", "at": int(WALL - 2 * HOUR)}}))
        self.set_keyed("systemctl", "server-backup.service", "", 1)
        self.c.slow(0)
        self.assertEqual(self.c.snapshot(0)["backup"]["at"], WALL - 2 * HOUR)

    def test_a_newer_result_replaces_the_saved_one(self):
        write(os.path.join(self.state, "units"), json.dumps(
            {"backup": {"result": "exit-code", "at": int(WALL - 30 * HOUR)}}))
        self.c.slow(0)
        self.assertEqual(json.loads(read(os.path.join(self.state, "units")))["backup"]["result"], "success")


class SlowSystem(Rig):
    def shutdown(self, clean, at, down_s=60):
        write(os.path.join(self.state, "last-shutdown"), json.dumps({"clean": clean, "at": at, "down_s": down_s}))
        self.c.slow(0)
        return self.c.snapshot(0)["system"]["shutdown"]

    def test_clean(self):
        self.assertEqual(self.shutdown(True, int(WALL - HOUR)),
                         {"clean": True, "at": int(WALL - HOUR), "down_s": 60, "level": "ok"})

    def test_recent_unclean_shutdown_warns(self):
        self.assertEqual(self.shutdown(False, int(WALL - 2 * 86400))["level"], "warn")

    def test_old_unclean_shutdown_is_forgotten(self):
        self.assertEqual(self.shutdown(False, int(WALL - 10 * 86400))["level"], "ok")

    def test_first_install(self):
        got = self.shutdown(None, None, None)
        self.assertEqual((got["clean"], got["at"], got["down_s"], got["level"]), (None, None, None, "ok"))

    def test_reboot_required(self):
        write(os.path.join(self.rundir, "reboot-required"), "")
        write(os.path.join(self.rundir, "reboot-required.pkgs"), "libc6\n")
        self.c.slow(0)
        self.assertEqual(self.c.snapshot(0)["system"]["reboot"],
                         {"required": True, "packages": ["libc6"], "level": "warn"})

    def test_reboot_not_required(self):
        self.c.slow(0)
        self.assertEqual(self.c.snapshot(0)["system"]["reboot"], {"required": False, "packages": [], "level": "ok"})

    def test_slow_writes_alive_and_saves_energy(self):
        self.c.energy.days["2026-12-18"] = 1.5
        self.c.slow(0)
        self.assertEqual(read(os.path.join(self.state, "alive")).strip(), str(int(WALL)))
        self.assertIn("2026-12-18 1.5000", read(os.path.join(self.state, "energy")))


class Stop(Rig):
    def test_saves_energy_and_alive(self):
        self.c.energy.days["2026-12-18"] = 2.25
        self.c.stop()
        self.assertEqual(read(os.path.join(self.state, "alive")).strip(), str(int(WALL)))
        self.assertEqual(read(os.path.join(self.state, "energy")), "2026-12-18 2.2500\n")


def shape(x):
    """Dict keys (as sets) down the tree; of a list the shape of its first item."""
    if isinstance(x, dict):
        return {k: shape(v) for k, v in x.items()}
    if isinstance(x, list):
        return [shape(x[0])] if x else []
    return None


def same_shape(test, got, want, path=""):
    if isinstance(want, dict):
        test.assertIsInstance(got, dict, path)
        test.assertEqual(set(got), set(want), path)
        for k in want:
            same_shape(test, got[k], want[k], f"{path}/{k}")
    elif isinstance(want, list) and want:
        test.assertIsInstance(got, list, path)
        test.assertEqual(len(got), len(want), path)
        for i, (g, w) in enumerate(zip(got, want)):
            same_shape(test, g, w, f"{path}[{i}]")


class Snapshot(Rig):
    def setUp(self):
        super().setUp()
        with open(EXAMPLE, encoding="utf-8") as f:
            self.example = json.load(f)

    def test_same_keys_as_the_example(self):
        snap = self.everything()
        self.assertEqual(list(snap), list(self.example))
        same_shape(self, shape(snap), shape(self.example))

    def test_hardware_row_order_and_kinds(self):
        snap = self.everything()
        self.assertEqual([(r["id"], r["kind"]) for r in snap["hardware"]],
                         [(r["id"], r["kind"]) for r in self.example["hardware"]])

    def test_network_and_filesystem_order(self):
        snap = self.everything()
        self.assertEqual([n["label"] for n in snap["network"]], ["Total", "Tailscale"])
        self.assertEqual([f["path"] for f in snap["filesystems"]], [f["path"] for f in self.example["filesystems"]])

    def test_json_serialisable_with_version_and_updated(self):
        snap = json.loads(json.dumps(self.everything()))
        self.assertEqual((snap["version"], snap["updated"]), (1, int(WALL)))

    def test_before_any_round(self):
        snap = self.c.snapshot(0)
        self.assertEqual((snap["version"], snap["updated"]), (1, int(WALL)))
        json.dumps(snap)

    def test_healthy_server_is_all_ok(self):
        snap = self.everything()
        self.assertEqual((snap["worst"], snap["counts"]), ("ok", {"warn": 0, "crit": 0}))

    def test_worst_and_counts(self):
        self.cpu_temp(90)                   # crit
        self.mem(available=100000)          # 90 % RAM: warn
        snap = self.everything()
        self.assertEqual((snap["worst"], snap["counts"]), ("crit", {"warn": 1, "crit": 1}))

    def test_a_container_problem_counts_once(self):
        self.docker(container("a", "exited", "always"))
        snap = self.everything()
        self.assertEqual((snap["worst"], snap["counts"]), ("crit", {"warn": 0, "crit": 1}))
