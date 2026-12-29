import importlib.util
import json
import stat
import tempfile
import unittest
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"


def load(name):
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


migration = load("meitou_config_migration")


class Migrate0510Tests(unittest.TestCase):
    def test_moves_heal_rates_and_sets_defaults(self):
        server = {"bedHealRate": 2, "bedrollHealRate": 3}
        user = {"squadXp": 1}
        result = migration.migrate_0510(server, user)
        self.assertNotIn("bedHealRate", server)
        self.assertEqual(user["bedHealRate"], 2)
        self.assertEqual(result["pluginsDir"], "off")
        self.assertEqual(result["townPropertyUpkeep"], 1)
        self.assertEqual(result["squadXp"], 1)

    def test_active_plugins_require_review(self):
        with self.assertRaises(RuntimeError):
            migration.migrate_0510({"pluginsDir": "mods"}, {})

    def test_write_atomic_preserves_mode(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "config.json"
            path.write_text("{}")
            path.chmod(0o640)
            migration.write_atomic(path, {"a": 1})
            self.assertEqual(json.loads(path.read_text()), {"a": 1})
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o640)


if __name__ == "__main__":
    unittest.main()
