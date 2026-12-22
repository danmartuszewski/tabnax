import contextlib
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).parent))
spec = importlib.util.spec_from_file_location("verify", Path(__file__).with_name("verify.py"))
verify = importlib.util.module_from_spec(spec)
spec.loader.exec_module(verify)


class VerificationEvidenceTests(unittest.TestCase):
    def test_failure_keeps_complete_console_status_and_previous_run(self):
        with tempfile.TemporaryDirectory() as temp:
            first = verify.VerificationRun(Path(temp), environment={"test": True})
            with self.assertRaises(subprocess.CalledProcessError) as error:
                first.stage("fixture", [sys.executable, "-c", "print('specific failure'); raise SystemExit(7)"])
            self.assertEqual(error.exception.returncode, 7)
            first.finish("failed")
            metadata = json.loads((first.output / "metadata.json").read_text())
            self.assertEqual(metadata["status"], "failed")
            self.assertEqual(metadata["stages"][0]["exitCode"], 7)
            self.assertIn("specific failure", (first.output / "fixture.log").read_text())
            second = verify.VerificationRun(Path(temp), environment={"test": True})
            self.assertNotEqual(first.output, second.output)
            self.assertTrue((first.output / "fixture.log").exists())

    def test_changed_source_cannot_be_reported_as_a_current_passing_run(self):
        with tempfile.TemporaryDirectory() as temp:
            source = Path(temp) / "Tabnax/View.swift"
            source.parent.mkdir(); source.write_text("first")
            run = verify.VerificationRun(Path(temp), environment={"test": True})
            run.stage("check", [sys.executable, "-c", "pass"])
            source.write_text("second")
            self.assertFalse(run.finish("passed"))
            metadata = json.loads((run.output / "metadata.json").read_text())
            self.assertTrue(metadata["sourceChangedDuringRun"])
            self.assertEqual(metadata["status"], "source-changed")

    def test_quiet_run_skips_only_tests_that_exist(self):
        # A renamed test would silently start opening windows again.
        source = "\n".join(path.read_text() for path in (verify.ROOT / "TabnaxTests").glob("*.swift"))
        for identifier in verify.NEEDS_DESKTOP:
            suite, _, test = identifier.partition("/")
            self.assertRegex(source, rf"final class {suite}\b")
            if test:
                self.assertRegex(source, rf"func {test}\(")

    def test_quiet_run_cannot_include_interface_automation(self):
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(verify.main(["--quiet", "--ui"]), 2)


if __name__ == "__main__":
    unittest.main()
