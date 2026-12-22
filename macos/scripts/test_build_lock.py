import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("build_lock", Path(__file__).with_name("build_lock.py"))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class BuildLockTests(unittest.TestCase):
    def invoke(self, directory, code):
        return subprocess.run([sys.executable, str(Path(module.__file__)), str(directory), "--",
                               sys.executable, "-c", code], capture_output=True, text=True)

    def test_contending_process_cannot_start_and_can_retry_after_release(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp) / "build"
            with module.build_lock(directory):
                rejected = self.invoke(directory, "print('child ran')")
                self.assertEqual(rejected.returncode, 1)
                self.assertNotIn("child ran", rejected.stdout)
                self.assertIn("Another Tabnax operation", rejected.stderr)
            accepted = self.invoke(directory, "print('child ran')")
            self.assertEqual(accepted.returncode, 0)
            self.assertIn("child ran", accepted.stdout)

    def test_failed_command_preserves_status_and_releases_lock(self):
        with tempfile.TemporaryDirectory() as temp:
            self.assertEqual(self.invoke(temp, "raise SystemExit(7)").returncode, 7)
            self.assertEqual(self.invoke(temp, "pass").returncode, 0)

    def test_symlink_aliases_share_one_lock(self):
        with tempfile.TemporaryDirectory() as temp:
            directory = Path(temp) / "build"
            alias = Path(temp) / "alias"
            with module.build_lock(directory):
                alias.symlink_to(directory, target_is_directory=True)
                self.assertEqual(self.invoke(alias, "pass").returncode, 1)


if __name__ == "__main__":
    unittest.main()
