#!/usr/bin/env python3
"""One cooperating owner for CloudShelf's existing emulator, never a phone."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
AVD = "CloudShelf_API_26"
ADB = Path("/opt/homebrew/share/android-commandlinetools/platform-tools/adb")


def validate_serial(serial):
    if not re.fullmatch(r"emulator-[0-9]+", serial):
        raise ValueError("Only an explicit emulator-N serial is allowed; phones are refused")


def validate_classes(classes):
    pattern = r"com\.sblock\.cloudshelf\.[A-Za-z0-9_.]+(?:#[A-Za-z0-9_]+)?"
    if not all(re.fullmatch(pattern, name) for name in classes.split(",")):
        raise ValueError("Use fully qualified CloudShelf test classes, optionally followed by #method")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("serial")
    actions = parser.add_mutually_exclusive_group(required=True)
    actions.add_argument("--verify-only", action="store_true")
    actions.add_argument("--classes")
    actions.add_argument("--check-lease", action="store_true", help=argparse.SUPPRESS)
    actions.add_argument("--roundtrip", metavar="OUTPUT_DIRECTORY")
    parser.add_argument("--reader-fixture", action="store_true", help="enable the isolated generated EPUB reader fixture")
    args = parser.parse_args()
    if args.reader_fixture and not args.classes:
        parser.error("--reader-fixture requires --classes")
    validate_serial(args.serial)
    if args.classes:
        validate_classes(args.classes)
    if any(os.environ.get(key) for key in ("ADB_SERVER_SOCKET", "ANDROID_ADB_SERVER_ADDRESS", "ANDROID_ADB_SERVER_PORT")):
        raise ValueError("Use the existing local authorized ADB server without overrides")
    lock_dir = Path.home() / ".local/state/cloudshelf/emulator-tests"
    lock_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    if lock_dir.is_symlink() or lock_dir.stat().st_mode & 0o777 != 0o700:
        raise ValueError("Unsafe emulator lock directory")
    lock_path = lock_dir / (AVD + ".lock")
    if args.check_lease:
        borrowed = int(os.environ.get("CLOUDSHELF_EMULATOR_LOCK_FD", "-1"))
        held, expected = os.fstat(borrowed), lock_path.stat()
        if (held.st_dev, held.st_ino) != (expected.st_dev, expected.st_ino):
            raise RuntimeError("Fixture did not inherit the project emulator lease")
        with lock_path.open() as handle:
            record = json.load(handle)
            if record.get("state") != "running" or record.get("serial") != args.serial:
                raise RuntimeError("Fixture lease does not match the active runner")
            try:
                fcntl.flock(handle.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return
            raise RuntimeError("Fixture lease is not held")
    fd = os.open(lock_path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError("CloudShelf emulator tests are already owned by another runner; wait for it to finish")
        os.lseek(fd, 0, os.SEEK_SET)
        previous = os.read(fd, 4096)
        if previous and json.loads(previous).get("state") == "running":
            raise RuntimeError("Previous runner did not record settlement. Inspect emulator/test processes before operator recovery; no stale-lock takeover")
        env = dict(os.environ, ANDROID_SERIAL=args.serial, ANDROID_HOME=str(ADB.parent.parent), CLOUDSHELF_EMULATOR_LOCK_FD=str(fd))
        def command(values):
            # Borrow the lock in every child, including the existing fixture script.
            return subprocess.run(values, cwd=ROOT, env=env, pass_fds=(fd,), text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        def adb(*values):
            result = command([str(ADB), "-s", args.serial, *values])
            if result.returncode:
                raise RuntimeError("ADB command failed; no automatic device-operation replay")
            return result.stdout
        def record(state, **details):
            os.lseek(fd, 0, os.SEEK_SET); os.ftruncate(fd, 0)
            os.write(fd, json.dumps(dict(state=state, pid=os.getpid(), serial=args.serial, avd=AVD, **details)).encode())
            os.fsync(fd)
        if adb("emu", "avd", "name").splitlines()[0].strip() != AVD or adb("shell", "getprop", "ro.kernel.qemu").strip() != "1":
            raise RuntimeError("Serial is not the existing CloudShelf project AVD")
        if "ActiveInstrumentation" in adb("shell", "dumpsys", "activity", "instrumentation"):
            raise RuntimeError("Instrumentation is already active on the project emulator")
        if args.verify_only:
            print("Verified idle CloudShelf_API_26 emulator ownership:", args.serial)
            return
        apks = ("android/app/build/outputs/apk/debug/app-debug.apk", "android/app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk")
        if any(not (ROOT / apk).is_file() for apk in apks):
            raise RuntimeError("Build the project debug and test APKs before running instrumentation")
        record("running")
        if args.roundtrip:
            result = command(["bash", "tools/sync-roundtrip-emulator.sh", args.serial, args.roundtrip])
            print(result.stdout, end="")
            record("settled", exitCode=result.returncode)
            return result.returncode
        for apk in apks:
            print(adb("install", "-r", str(ROOT / apk)), end="")
        instrument = ["shell", "am", "instrument", "-w", "-e", "class", args.classes]
        if args.reader_fixture:
            instrument += ["-e", "readerFixture", "true"]
        instrument.append("com.sblock.cloudshelf.debug.test/androidx.test.runner.AndroidJUnitRunner")
        output = adb(*instrument)
        print(output, end="")
        passed = bool(re.search(r"OK \([0-9]+ tests?\)", output)) and "FAILURES!!!" not in output
        record("settled", testsPassed=passed)
        return 0 if passed else 1
    finally:
        os.close(fd)


if __name__ == "__main__":
    try:
        sys.exit(main() or 0)
    except (ValueError, RuntimeError, OSError) as error:
        print(str(error), file=sys.stderr)
        sys.exit(2)
