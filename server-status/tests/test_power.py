"""Power estimate (D8)."""

import unittest

from helpers import load_collector, make_settings

ss = load_collector()
S = make_settings()      # GPU 5..75 W, HDD 1 / 4 / 6 W, rest 18 W, PSU 0.85
GPU = {"temp_c": 40, "load_pct": 0, "pstate": "P8"}


def watts(cpu_w, gpu=None, hdds=(), s=S):
    return ss.estimate_power(s, cpu_w, gpu, list(hdds))


class EstimatePower(unittest.TestCase):
    def test_no_rapl_no_estimate(self):
        self.assertIsNone(watts(None, GPU, [{"asleep": False, "busy": True}]))

    def test_cpu_gpu_idle_and_rest_over_efficiency(self):
        self.assertAlmostEqual(watts(10.0), (10 + 5 + 18) / 0.85)

    def test_gpu_scales_with_load(self):
        self.assertAlmostEqual(watts(0, dict(GPU, load_pct=100)), (75 + 18) / 0.85)
        self.assertAlmostEqual(watts(0, dict(GPU, load_pct=50)), (40 + 18) / 0.85)
        self.assertAlmostEqual(watts(0, dict(GPU, load_pct=0)), (5 + 18) / 0.85)

    def test_missing_gpu_counts_as_idle(self):
        self.assertAlmostEqual(watts(0, None), watts(0, GPU))

    def test_hdd_states(self):
        base = 5 + 18
        for hdd, w in (({"asleep": True, "busy": False}, 1), ({"asleep": False, "busy": False}, 4),
                       ({"asleep": False, "busy": True}, 6), ({"asleep": None, "busy": False}, 4),
                       ({"asleep": None, "busy": True}, 6), ({"asleep": True, "busy": True}, 1)):
            with self.subTest(hdd=hdd):
                self.assertAlmostEqual(watts(0, None, [hdd]), (base + w) / 0.85)

    def test_several_hdds_add_up(self):
        hdds = [{"asleep": True, "busy": False}, {"asleep": False, "busy": True}]
        self.assertAlmostEqual(watts(2, GPU, hdds), (2 + 5 + 1 + 6 + 18) / 0.85)

    def test_settings_are_read_as_strings(self):
        s = make_settings(POWER_REST_W="30", POWER_PSU_EFFICIENCY="0.5")
        self.assertAlmostEqual(watts(0, None, s=s), (5 + 30) / 0.5)


if __name__ == "__main__":
    unittest.main()
