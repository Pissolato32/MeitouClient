import unittest
from pathlib import Path

UNITS = Path(__file__).resolve().parents[1] / "systemd"


class SystemdUnitTests(unittest.TestCase):
    def test_services_have_execstart(self):
        services = sorted(UNITS.glob("*.service"))
        self.assertTrue(services)
        for unit in services:
            text = unit.read_text()
            self.assertIn("[Service]", text, unit.name)
            self.assertIn("ExecStart=", text, unit.name)
            self.assertIn("UMask=0077", text, unit.name)

    def test_timers_reference_existing_services(self):
        timers = sorted(UNITS.glob("*.timer"))
        self.assertTrue(timers)
        for unit in timers:
            text = unit.read_text()
            self.assertIn("[Timer]", text, unit.name)
            for line in text.splitlines():
                if line.startswith("Unit="):
                    target = line.split("=", 1)[1].strip()
                    self.assertTrue((UNITS / target).exists(), f"{unit.name} -> {target}")


if __name__ == "__main__":
    unittest.main()
