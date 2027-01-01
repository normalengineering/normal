#!/usr/bin/env python3
import argparse
import fcntl
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path
from urllib.parse import unquote

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / ".build"
TARGETS = {"unit": "NormalTests", "ui": "NormalUITests"}


def parse_arguments():
    parser = argparse.ArgumentParser(description="Run the unit or UI tests of this checkout on a free simulator.")
    parser.add_argument("kind", choices=TARGETS)
    parser.add_argument("tests", nargs="*", help="KeyTests or 'KeyTests/storesNameAndType()'")
    parser.add_argument("--all", action="store_true", help="run every UI test")
    parser.add_argument("--simulator", metavar="UDID", help="use this simulator instead of a free iPhone")
    arguments = parser.parse_intermixed_args()
    if arguments.all and arguments.tests:
        parser.error("--all runs every test, so don't name any")
    if arguments.kind == "ui" and not arguments.all and not arguments.tests:
        parser.error("name the UI tests to run, or pass --all")
    return arguments


def find_simulators(kind, udid):
    listing = subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"])
    versions = []
    simulators = []
    for runtime, devices in json.loads(listing)["devices"].items():
        system, _, version = runtime.rpartition(".")[2].partition("-")
        if system == "iOS":
            version = tuple(int(part) for part in version.split("-"))
            versions.append(version)
            simulators += [dict(device, version=version) for device in devices if os.path.isdir(device["dataPath"])]
    if udid is not None:
        return [simulator for simulator in simulators if simulator["udid"] == udid]

    majors = sorted({version[0] for version in versions})[-2:]
    allowed = sorted(versions)[-1:] if kind == "ui" else [version for version in versions if version[0] in majors]
    iphones = [
        simulator
        for simulator in simulators
        if simulator["version"] in allowed and "iPhone" in simulator["deviceTypeIdentifier"]
    ]
    return sorted(iphones, key=lambda iphone: (iphone["version"], iphone["state"] == "Booted"), reverse=True)


def lock_first_free(folders, description):
    waiting = False
    while True:
        for index, folder in enumerate(folders):
            lock = os.open(folder, os.O_RDONLY)
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return index, lock
            except BlockingIOError:
                os.close(lock)
        if not waiting:
            print(f"Waiting for {description}", flush=True)
            waiting = True
        time.sleep(1)


def walk(nodes):
    for node in nodes:
        yield node
        yield from walk(node.get("children", []))


def case_name(node):
    url = unquote(node.get("nodeIdentifierURL") or "")
    return url.partition("/Normal/")[2] or node["name"]


def read_test_cases(bundle):
    result = subprocess.run(
        ["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", bundle],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        errors="replace",
    )
    if result.returncode != 0:
        print(f"xcresulttool could not read {bundle} (exit {result.returncode})", file=sys.stderr)
        if result.stderr:
            print(result.stderr.strip(), file=sys.stderr)
        return None
    return {
        case_name(node): node
        for node in walk(json.loads(result.stdout)["testNodes"])
        if node["nodeType"] == "Test Case"
    }


def print_build_errors(log):
    for line in dict.fromkeys(log.read_text(errors="replace").splitlines()):
        if ": error:" in line:
            print(line)


def main():
    arguments = parse_arguments()
    target = TARGETS[arguments.kind]
    filters = [f"{target}/{test}" for test in arguments.tests] or [target]

    simulators = find_simulators(arguments.kind, arguments.simulator)
    if not simulators:
        sys.exit("No matching simulator found")
    BUILD.mkdir(exist_ok=True)
    _, build_lock = lock_first_free([BUILD], "the other test run in this checkout")
    index, simulator_lock = lock_first_free([simulator["dataPath"] for simulator in simulators], "a free simulator")
    simulator = simulators[index]
    version = ".".join(str(part) for part in simulator["version"])

    log = BUILD / f"{arguments.kind}.log"
    bundle = BUILD / f"{arguments.kind}.xcresult"
    shutil.rmtree(bundle, ignore_errors=True)
    command = [
        "xcodebuild", "test",
        "-project", "Normal.xcodeproj",
        "-scheme", "Normal",
        "-destination", f"id={simulator['udid']}",
        "-derivedDataPath", BUILD / "DerivedData",
        "-resultBundlePath", bundle,
        "-enableCodeCoverage", "NO",
        "-collect-test-diagnostics", "never",
        "COMPILER_INDEX_STORE_ENABLE=NO",
        "CODE_SIGNING_ALLOWED=NO",
        *(f"-only-testing:{name}" for name in filters),
    ]
    print(f"Testing on {simulator['name']} (iOS {version}), log: {log}", flush=True)
    start = time.monotonic()
    with log.open("w") as output:
        status = subprocess.run(
            command, cwd=ROOT, stdout=output, stderr=subprocess.STDOUT, pass_fds=(build_lock, simulator_lock)
        ).returncode

    cases = read_test_cases(bundle)
    if cases is None:
        if status != 0:
            print_build_errors(log)
        sys.exit(1)
    ran = [name for name, case in cases.items() if case["result"] != "Skipped"]
    failed = [name for name in ran if cases[name]["result"] == "Failed"]
    unmatched = [name for name in filters if not any(f"{test}/".startswith(f"{name}/") for test in ran)]

    for name in failed:
        print(f"Failed: {name}")
        for node in walk([cases[name]]):
            if node["nodeType"] == "Failure Message":
                print(f"  {node['name']}")
    if status != 0 and not failed:
        print_build_errors(log)
    for name in unmatched:
        print(f"No test ran for {name}")
    success = status == 0 and not failed and not unmatched
    print(
        f"{'PASS' if success else 'FAIL'}: {len(ran) - len(failed)} passed, {len(failed)} failed, "
        f"{len(cases) - len(ran)} skipped in {time.monotonic() - start:.0f} s"
    )
    sys.exit(0 if success else 1)


if __name__ == "__main__":
    main()
