"""Fast tier: readers of /proc and /sys, the GPU line parser and the Gpu thread."""

import time
import unittest

from helpers import Sandbox, hwmon, load_collector

ss = load_collector()

STAT = """cpu  100 10 50 800 40 5 5 2 7 9
cpu0 50 5 25 400 20 2 3 1 0 0
intr 12345 1 2 3
ctxt 99
"""

MEMINFO = """MemTotal:       16252928 kB
MemFree:         1000000 kB
MemAvailable:    6500000 kB
Buffers:          100000 kB
SwapTotal:       5872024 kB
SwapFree:        5000000 kB
"""

DISKSTATS = """   8       0 sda 1000 10 2048 100 500 5 4096 50 0 100 150 0 0 0 0 0 0
   8       1 sda1 900 10 1000 90 400 5 3000 40 0 90 130 0 0 0 0 0 0
   8      16 sdb 7 0 70 1 8 0 80 1 0 1 2 0 0 0 0 0 0
 259       0 nvme0n1 5 0 55 1 6 0 66 1 0 1 2 0 0 0 0 0 0
"""

NETDEV = """Inter-|   Receive                                                |  Transmit
 face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
    lo: 1000 10 0 0 0 0 0 0 2000 20 0 0 0 0 0 0
  eno1: 123456789 1000 0 0 0 0 0 5 987654321 900 0 0 0 0 0 0
tailscale0:5555 5 0 0 0 0 0 0 6666 6 0 0 0 0 0 0
"""


class ReadCpuTimes(Sandbox):
    ss = ss

    def test_busy_and_total_from_the_first_eight_numbers(self):
        self.proc("stat", STAT)
        # total = 100+10+50+800+40+5+5+2 = 1012; busy = total - idle(800) - iowait(40)
        self.assertEqual(ss.read_cpu_times(), (172, 1012))

    def test_missing_file(self):
        self.assertIsNone(ss.read_cpu_times())


class ReadCpuTemp(Sandbox):
    ss = ss

    def test_coretemp_among_other_chips(self):
        hwmon(self.sysdir, 0, "nvme", temp1_input=45000)
        hwmon(self.sysdir, 1, "coretemp", temp1_input=31500)
        self.assertEqual(ss.read_cpu_temp(), 31.5)

    def test_no_coretemp(self):
        hwmon(self.sysdir, 0, "nvme", temp1_input=45000)
        self.assertIsNone(ss.read_cpu_temp())

    def test_no_hwmon_at_all(self):
        self.assertIsNone(ss.read_cpu_temp())

    def test_coretemp_without_temp1(self):
        hwmon(self.sysdir, 0, "coretemp", temp2_input=40000)
        self.assertIsNone(ss.read_cpu_temp())


class ReadRaplEnergy(Sandbox):
    ss = ss

    def rapl(self, **files):
        for name, value in files.items():
            self.sys(f"class/powercap/intel-rapl:0/{name}", f"{value}\n")

    def test_energy_and_range(self):
        self.rapl(energy_uj=123456789, max_energy_range_uj=262143328850)
        self.assertEqual(ss.read_rapl_energy_uj(), (123456789, 262143328850))

    def test_missing_directory(self):
        self.assertIsNone(ss.read_rapl_energy_uj())

    def test_missing_energy_file(self):
        self.rapl(max_energy_range_uj=1000)
        self.assertIsNone(ss.read_rapl_energy_uj())


class ReadFans(Sandbox):
    ss = ss
    FANS = [{"n": 1, "label": "CPU"}, {"n": 2, "label": "System 1"}]

    def chip(self, name="it8686_30040607", **files):
        hwmon(self.sysdir, 3, "nvme", temp1_input=1)
        hwmon(self.sysdir, 4, name, **files)

    def test_row_fields_and_order(self):
        self.chip(fan1_input=1205, pwm1_enable=2, fan2_input=1019, pwm2_enable=1)
        rows = ss.read_fans([{"n": 2, "label": "System 1"}, {"n": 1, "label": "CPU"}], "it8686")
        self.assertEqual(rows, [
            {"n": 2, "label": "System 1", "rpm": 1019, "mode": "manual", "level": "ok"},
            {"n": 1, "label": "CPU", "rpm": 1205, "mode": "auto", "level": "ok"}])

    def test_mode_mapping(self):
        for enable, mode in ((0, "manual"), (1, "manual"), (2, "auto"), (3, "auto"), (5, "auto")):
            with self.subTest(pwm_enable=enable):
                self.chip(fan1_input=900, pwm1_enable=enable)
                self.assertEqual(ss.read_fans(self.FANS[:1], "it8686")[0]["mode"], mode)

    def test_missing_pwm_enable_gives_no_mode(self):
        self.chip(fan1_input=900)
        row = ss.read_fans(self.FANS[:1], "it8686")[0]
        self.assertEqual((row["rpm"], row["mode"], row["level"]), (900, None, "ok"))

    def test_zero_rpm_is_critical(self):
        self.chip(fan1_input=0, pwm1_enable=2)
        row = ss.read_fans(self.FANS[:1], "it8686")[0]
        self.assertEqual((row["rpm"], row["level"]), (0, "crit"))

    def test_missing_fan_file_keeps_the_row(self):
        self.chip(fan1_input=900, pwm1_enable=2)
        row = ss.read_fans(self.FANS, "it8686")[1]
        self.assertEqual(row, {"n": 2, "label": "System 1", "rpm": None, "mode": None, "level": "ok"})

    def test_missing_chip(self):
        hwmon(self.sysdir, 0, "coretemp", temp1_input=1)
        rows = ss.read_fans(self.FANS, "it8686")
        self.assertEqual([(r["rpm"], r["mode"], r["level"]) for r in rows], [(None, None, "ok")] * 2)

    def test_chip_name_without_address(self):
        self.chip(name="it8686", fan1_input=700, pwm1_enable=2)
        self.assertEqual(ss.read_fans(self.FANS[:1], "it8686")[0]["rpm"], 700)

    def test_chip_name_must_match_up_to_the_underscore(self):
        self.chip(name="it86860", fan1_input=700, pwm1_enable=2)
        self.assertIsNone(ss.read_fans(self.FANS[:1], "it8686")[0]["rpm"])


class ReadMeminfo(Sandbox):
    ss = ss

    def test_values_in_bytes(self):
        self.proc("meminfo", MEMINFO)
        self.assertEqual(ss.read_meminfo(), {
            "MemTotal": 16252928 * 1024, "MemAvailable": 6500000 * 1024,
            "SwapTotal": 5872024 * 1024, "SwapFree": 5000000 * 1024})

    def test_missing_file(self):
        self.assertIsNone(ss.read_meminfo())


class ReadDiskstats(Sandbox):
    ss = ss

    def test_sectors_read_and_written(self):
        self.proc("diskstats", DISKSTATS)
        self.assertEqual(ss.read_diskstats(["sda", "nvme0n1"]),
                         {"sda": (2048, 4096), "nvme0n1": (55, 66)})

    def test_partitions_are_not_confused_with_disks(self):
        self.proc("diskstats", DISKSTATS)
        self.assertEqual(ss.read_diskstats(["sda1"]), {"sda1": (1000, 3000)})

    def test_unknown_names_left_out(self):
        self.proc("diskstats", DISKSTATS)
        self.assertEqual(ss.read_diskstats(["sdz", "sdb"]), {"sdb": (70, 80)})

    def test_missing_file(self):
        self.assertIsNone(ss.read_diskstats(["sda"]))


class ReadNet(Sandbox):
    ss = ss

    def test_rx_and_tx_bytes(self):
        self.proc("net/dev", NETDEV)
        self.assertEqual(ss.read_net(["eno1", "lo"]),
                         {"eno1": (123456789, 987654321), "lo": (1000, 2000)})

    def test_no_space_after_the_colon(self):
        self.proc("net/dev", NETDEV)
        self.assertEqual(ss.read_net(["tailscale0"]), {"tailscale0": (5555, 6666)})

    def test_interface_not_found_left_out(self):
        self.proc("net/dev", NETDEV)
        self.assertEqual(ss.read_net(["wlan0"]), {})

    def test_missing_file(self):
        self.assertIsNone(ss.read_net(["eno1"]))


class ReadUptime(Sandbox):
    ss = ss

    def test_first_number(self):
        self.proc("uptime", "99141.52 380000.11\n")
        self.assertEqual(ss.read_uptime(), 99141.52)

    def test_missing_file(self):
        self.assertIsNone(ss.read_uptime())


class ParseGpuLine(unittest.TestCase):
    def test_normal_line(self):
        self.assertEqual(ss.parse_gpu_line("29, 0, P8"), {"temp_c": 29, "load_pct": 0, "pstate": "P8"})

    def test_trailing_newline_and_busy_gpu(self):
        self.assertEqual(ss.parse_gpu_line("71, 98, P0\n"), {"temp_c": 71, "load_pct": 98, "pstate": "P0"})

    def test_not_available(self):
        self.assertIsNone(ss.parse_gpu_line("[N/A], [N/A], [N/A]"))

    def test_empty_and_garbage(self):
        for line in ("", "\n", "garbage", "1, 2"):
            with self.subTest(line=line):
                self.assertIsNone(ss.parse_gpu_line(line))


class GpuThread(Sandbox):
    ss = ss

    def wait_latest(self, gpu, seconds=3.0):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            got = gpu.latest(time.monotonic())
            if got is not None:
                return got
            time.sleep(0.05)
        return None

    def test_reads_a_line_from_a_long_running_nvidia_smi(self):
        self.fake("nvidia-smi", 'echo "30, 5, P2"\nexec sleep 2')
        gpu = ss.Gpu(1)
        gpu.start()
        self.assertEqual(self.wait_latest(gpu), {"temp_c": 30, "load_pct": 5, "pstate": "P2"})
        line = self.args("nvidia-smi")[0]
        self.assertIn("--query-gpu=temperature.gpu,utilization.gpu,pstate", line)
        self.assertIn("--format=csv,noheader,nounits", line)
        self.assertIn("-l 1", line)

    def test_missing_nvidia_smi(self):
        gpu = ss.Gpu(1)
        gpu.start()
        time.sleep(0.2)
        self.assertIsNone(gpu.latest(time.monotonic()))

    def test_nothing_read_yet(self):
        self.assertIsNone(ss.Gpu(5).latest(time.monotonic()))

    def test_old_line_is_dropped_after_two_intervals(self):
        gpu = ss.Gpu(1)
        line = {"temp_c": 40, "load_pct": 1, "pstate": "P8"}
        gpu.last = (100.0, line)
        self.assertEqual(gpu.latest(101.0), line)
        self.assertIsNone(gpu.latest(103.0))


if __name__ == "__main__":
    unittest.main()
