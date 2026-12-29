import importlib.util
import os
import unittest
from pathlib import Path
from unittest import mock

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"


def load(name):
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


sizing_mod = load("meitou_sizing")


class MemToGibTests(unittest.TestCase):
    def test_units(self):
        self.assertEqual(sizing_mod.mem_to_gib("6g"), 6.0)
        self.assertEqual(sizing_mod.mem_to_gib("512m"), 0.5)
        self.assertEqual(sizing_mod.mem_to_gib("1024k"), 1024 / 1024**2)
        self.assertEqual(sizing_mod.mem_to_gib("1t"), 1024.0)
        self.assertEqual(sizing_mod.mem_to_gib("2"), 2.0)
        self.assertEqual(sizing_mod.mem_to_gib(" 1.5 G "), 1.5)

    def test_invalid(self):
        for value in ("", "abc", "6x", "-1g"):
            with self.assertRaises(ValueError, msg=value):
                sizing_mod.mem_to_gib(value)


class SizingTests(unittest.TestCase):
    def test_defaults(self):
        with mock.patch.dict(os.environ, {}, clear=True):
            size = sizing_mod.sizing()
        self.assertEqual(size["lab_memory"], "6g")
        self.assertEqual(size["bots_memory"], "512m")
        self.assertEqual(size["min_start_gib"], 6.0 + 0.5 + 1.5)

    def test_env_and_flags(self):
        env = {"MEITOU_HOMOLOG_LAB_MEMORY": "4g"}
        with mock.patch.dict(os.environ, env, clear=True):
            size = sizing_mod.sizing(bots_memory="1g", host_reserve=1, min_runtime=3)
        self.assertEqual(size["lab_gib"], 4.0)
        self.assertEqual(size["min_start_gib"], 6.0)
        self.assertEqual(sizing_mod.build_min_gib("5g", size), 8.0)

    def test_invalid_parameters(self):
        with self.assertRaises(ValueError):
            sizing_mod.sizing(lab_memory="0g")
        with self.assertRaises(ValueError):
            sizing_mod.sizing(host_reserve=-1)


if __name__ == "__main__":
    unittest.main()
