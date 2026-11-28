import contextlib
import fcntl
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("runner", Path(__file__).with_name("emulator-tests.py"))
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


class EmulatorRunnerTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name)
        self.lock = self.home / ".local/state/cloudshelf/emulator-tests/CloudShelf_API_26.lock"
        self.lock.parent.mkdir(parents=True, mode=0o700)
        self.addCleanup(patch.stopall)
        patch.object(Path, "home", return_value=self.home).start()
        patch.dict(os.environ, {key: "" for key in ("ADB_SERVER_SOCKET", "ANDROID_ADB_SERVER_ADDRESS", "ANDROID_ADB_SERVER_PORT")}).start()
        self.command = patch.object(runner.subprocess, "run").start()
        self.command.side_effect = [subprocess.CompletedProcess([], 0, text) for text in ("CloudShelf_API_26\nOK\n", "1\n", "ACTIVITY MANAGER INSTRUMENTATION\n")]

    def run_main(self, *args):
        with patch("sys.argv", ["emulator-tests.py", *args]), contextlib.redirect_stdout(io.StringIO()):
            return runner.main()

    def test_phone_refused_before_adb(self):
        for serial in ("R5CT00000000", "192.0.2.10:34479", "emulator-5556;reboot"):
            with self.assertRaises(ValueError): self.run_main(serial, "--verify-only")
        self.command.assert_not_called()

    def test_test_argument_injection_refused(self):
        with self.assertRaises(ValueError): self.run_main("emulator-5556", "--classes", "com.sblock.cloudshelf.Test;reboot")
        self.command.assert_not_called()

    def test_reader_fixture_requires_test_classes(self):
        with self.assertRaises(SystemExit):
            self.run_main("emulator-5556", "--verify-only", "--reader-fixture")
        self.command.assert_not_called()

    def test_reader_fixture_argument_is_passed_to_instrumentation(self):
        root = self.home / "repo"
        for relative in ("android/app/build/outputs/apk/debug/app-debug.apk", "android/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk"):
            path = root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()
        self.command.side_effect = [subprocess.CompletedProcess([], 0, text) for text in (
            "CloudShelf_API_26\nOK\n", "1\n", "", "Success\n", "Success\n", "OK (1 test)\n",
        )]
        with patch.object(runner, "ROOT", root):
            self.assertEqual(0, self.run_main(
                "emulator-5556", "--classes", "com.sblock.cloudshelf.ReaderTest#verticalLayout", "--reader-fixture",
            ))
        self.assertEqual(
            ["shell", "am", "instrument", "-w", "-e", "class", "com.sblock.cloudshelf.ReaderTest#verticalLayout",
             "-e", "readerFixture", "true", "com.sblock.cloudshelf.debug.test/androidx.test.runner.AndroidJUnitRunner"],
            self.command.call_args_list[-1].args[0][3:],
        )

    def test_existing_owner_refused(self):
        with self.lock.open("w") as handle:
            fcntl.flock(handle.fileno(), fcntl.LOCK_EX)
            with self.assertRaisesRegex(RuntimeError, "already owned"): self.run_main("emulator-5556", "--verify-only")
        self.command.assert_not_called()

    def test_unsettled_owner_not_reclaimed(self):
        self.lock.write_text(json.dumps({"state": "running", "pid": 999999999}))
        with self.assertRaisesRegex(RuntimeError, "did not record settlement"): self.run_main("emulator-5556", "--verify-only")
        self.command.assert_not_called()

    def test_remote_adb_override_refused(self):
        with patch.dict(os.environ, {"ADB_SERVER_SOCKET": "tcp:other:5037"}):
            with self.assertRaises(ValueError): self.run_main("emulator-5556", "--verify-only")
        self.command.assert_not_called()

    def test_other_avd_refused(self):
        self.command.side_effect = [subprocess.CompletedProcess([], 0, "AnotherProject\nOK\n")]
        with self.assertRaisesRegex(RuntimeError, "project AVD"): self.run_main("emulator-5556", "--verify-only")

    def test_active_instrumentation_refused(self):
        self.command.side_effect = [subprocess.CompletedProcess([], 0, text) for text in ("CloudShelf_API_26\nOK\n", "1\n", "ActiveInstrumentation{running}")]
        with self.assertRaisesRegex(RuntimeError, "already active"): self.run_main("emulator-5556", "--verify-only")

    def test_verified_read_only_probe_uses_explicit_serial_and_inherits_lock(self):
        self.run_main("emulator-5556", "--verify-only")
        self.assertEqual(3, self.command.call_count)
        for call in self.command.call_args_list:
            self.assertEqual(["-s", "emulator-5556"], call.args[0][1:3])
            self.assertEqual(1, len(call.kwargs["pass_fds"]))

    def test_borrowed_lease_is_checked_without_device_operations(self):
        with self.lock.open("w+") as handle:
            json.dump(dict(state="running", serial="emulator-5556"), handle); handle.flush()
            fcntl.flock(handle.fileno(), fcntl.LOCK_EX)
            with patch.dict(os.environ, {"CLOUDSHELF_EMULATOR_LOCK_FD": str(handle.fileno())}):
                self.run_main("emulator-5556", "--check-lease")
                with self.assertRaisesRegex(RuntimeError, "does not match"): self.run_main("emulator-5558", "--check-lease")
        self.command.assert_not_called()


if __name__ == "__main__":
    unittest.main()
