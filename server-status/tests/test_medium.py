"""Medium tier: disk temperature and sleep, free space, containers."""

import json
import os

from helpers import Sandbox, load_collector

ss = load_collector()

SMART = json.dumps({"temperature": {"current": 38}, "smart_status": {"passed": True}})
DEV = "/dev/disk/by-id/ata-X"


class ReadDisk(Sandbox):
    ss = ss

    def smartctl(self, out="", code=0):
        self.fake_out("smartctl", out, code)

    def test_awake_disk(self):
        self.smartctl(SMART, 0)
        self.assertEqual(ss.read_disk(DEV), {"asleep": False, "temp_c": 38})

    def test_does_not_wake_the_disk(self):
        self.smartctl(SMART, 0)
        ss.read_disk(DEV)
        line = self.args("smartctl")[0]
        for part in ("-n standby,3", "-j", "-A", DEV):
            self.assertIn(part, line)

    def test_exit_3_means_asleep(self):
        self.smartctl("", 3)
        self.assertEqual(ss.read_disk(DEV), {"asleep": True, "temp_c": None})

    def test_exit_bits_0_and_1_mean_unreadable(self):
        for code in (1, 2, 5, 6, 65, 130):
            with self.subTest(code=code):
                self.smartctl(SMART, code)
                self.assertIsNone(ss.read_disk(DEV))

    def test_other_bits_are_warnings_and_still_read(self):
        for code in (4, 8, 16, 64, 128, 72):
            with self.subTest(code=code):
                self.smartctl(SMART, code)
                self.assertEqual(ss.read_disk(DEV), {"asleep": False, "temp_c": 38})

    def test_no_json(self):
        self.smartctl("not json at all", 0)
        self.assertIsNone(ss.read_disk(DEV))

    def test_no_temperature_in_the_json(self):
        self.smartctl(json.dumps({"smart_status": {"passed": True}}), 0)
        self.assertEqual(ss.read_disk(DEV), {"asleep": False, "temp_c": None})

    def test_smartctl_missing(self):
        self.assertIsNone(ss.read_disk(DEV))


BTRFS = """Overall:
    Device size:		     4000787030016
    Device allocated:		     1000000000000
    Device unallocated:		     3000787030016
    Device missing:		                 0
    Used:			      80000000000
    Free (estimated):		     3958000000000	(min: 3900000000000)
    Free (statfs, df):		     3958000000000
    Data ratio:				  1.00

/dev/sda1, ID: 1
   Device size:		     4000787030016
   Device slack:		                 0
"""


class ReadFree(Sandbox):
    ss = ss

    def mounts(self, *entries):
        self.proc("mounts", "".join(f"{dev} {mp} {typ} rw,relatime 0 0\n" for dev, mp, typ in entries))

    def test_btrfs_uses_its_own_estimate(self):
        self.mounts(("/dev/sda1", "/srv/data", "btrfs"))
        self.fake_out("btrfs", BTRFS)
        self.assertEqual(ss.read_free("/srv/data"), (3958000000000, 4000787030016))
        line = self.args("btrfs")[0]
        self.assertIn("-b", line)
        self.assertIn("/srv/data", line)

    def test_btrfs_command_fails(self):
        self.mounts(("/dev/sda1", "/srv/data", "btrfs"))
        self.fake_out("btrfs", "", 1)
        self.assertIsNone(ss.read_free("/srv/data"))

    def test_other_file_systems_use_statvfs(self):
        # the btrfs fake would give other numbers: it must not be asked for an ext4 mount
        self.mounts(("/dev/sda1", "/", "btrfs"), ("/dev/sdb1", self.tmp, "ext4"))
        self.fake_out("btrfs", BTRFS)
        v = os.statvfs(self.tmp)
        self.assertEqual(ss.read_free(self.tmp), (v.f_bavail * v.f_frsize, v.f_blocks * v.f_frsize))
        self.assertEqual(self.args("btrfs"), [])

    def test_mount_type_is_of_the_entry_for_that_mount_point(self):
        self.mounts(("/dev/sda1", "/", "ext4"), ("/dev/sdb1", "/srv/data", "btrfs"))
        self.fake_out("btrfs", BTRFS)
        self.assertEqual(ss.read_free("/srv/data")[1], 4000787030016)

    def test_unreadable(self):
        self.mounts(("/dev/sdb1", "/nonexistent-folder", "ext4"))
        self.assertIsNone(ss.read_free("/nonexistent-folder"))


def container(name, status="running", health=None, restart="no"):
    state = {"Status": status}
    if health:
        state["Health"] = {"Status": health}
    return {"Name": "/" + name, "State": state, "HostConfig": {"RestartPolicy": {"Name": restart}}}


class ReadContainers(Sandbox):
    ss = ss

    def docker(self, *containers, ps_code=0, inspect_code=0):
        self.fake_keyed("docker", first=True)
        ids = "".join(f"id{i}\n" for i, _ in enumerate(containers))
        self.set_keyed("docker", "ps", ids, ps_code)
        self.set_keyed("docker", "inspect", json.dumps(list(containers)), inspect_code)

    def test_all_fine(self):
        self.docker(container("a"), container("b", health="healthy", restart="always"))
        self.assertEqual(ss.read_containers(), {"running": 2, "total": 2, "problems": [], "level": "ok"})

    def test_no_containers(self):
        self.docker()
        self.assertEqual(ss.read_containers(), {"running": 0, "total": 0, "problems": [], "level": "ok"})

    def test_stopped_with_restart_policy_is_critical(self):
        for policy in ("always", "unless-stopped"):
            with self.subTest(policy=policy):
                self.docker(container("web", "exited", restart=policy), container("db"))
                r = ss.read_containers()
                self.assertEqual(r["problems"], [{"name": "web", "problem": "stopped", "severity": "crit"}])
                self.assertEqual((r["running"], r["total"], r["level"]), (1, 2, "crit"))

    def test_stopped_without_restart_policy_is_fine(self):
        self.docker(container("job", "exited", restart="no"), container("job2", "exited", restart="on-failure"))
        r = ss.read_containers()
        self.assertEqual((r["problems"], r["level"], r["running"], r["total"]), ([], "ok", 0, 2))

    def test_restarting_is_a_warning_even_with_a_restart_policy(self):
        self.docker(container("loop", "restarting", restart="always"))
        r = ss.read_containers()
        self.assertEqual(r["problems"], [{"name": "loop", "problem": "restarting", "severity": "warn"}])
        self.assertEqual((r["running"], r["level"]), (0, "warn"))

    def test_unhealthy_running_is_a_warning(self):
        self.docker(container("api", health="unhealthy"))
        r = ss.read_containers()
        self.assertEqual(r["problems"], [{"name": "api", "problem": "unhealthy", "severity": "warn"}])
        self.assertEqual((r["running"], r["level"]), (1, "warn"))

    def test_starting_health_is_not_a_problem(self):
        self.docker(container("api", health="starting"))
        self.assertEqual(ss.read_containers()["problems"], [])

    def test_one_problem_per_container_first_that_applies(self):
        self.docker(container("a", "exited", health="unhealthy", restart="always"),
                    container("b", "restarting", health="unhealthy"))
        self.assertEqual([(p["name"], p["problem"]) for p in ss.read_containers()["problems"]],
                         [("a", "stopped"), ("b", "restarting")])

    def test_problems_sorted_by_name_and_level_is_the_worst(self):
        self.docker(container("zeta", "restarting"), container("alpha", health="unhealthy"),
                    container("mid", "exited", restart="always"))
        r = ss.read_containers()
        self.assertEqual([p["name"] for p in r["problems"]], ["alpha", "mid", "zeta"])
        self.assertEqual(r["level"], "crit")

    def test_docker_ps_fails(self):
        self.docker(container("a"), ps_code=1)
        self.assertIsNone(ss.read_containers())

    def test_docker_inspect_fails(self):
        self.docker(container("a"), inspect_code=1)
        self.assertIsNone(ss.read_containers())

    def test_docker_missing(self):
        self.assertIsNone(ss.read_containers())
