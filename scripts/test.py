#!/usr/bin/env python3
from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import os
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path
from typing import Dict, List, Optional, Sequence, Tuple
from urllib.parse import unquote

SCHEME = "Normal"
PROJECT = "Normal.xcodeproj"
UNIT_TARGET = "NormalTests"
UI_TARGET = "NormalUITests"
CACHE_ROOT = Path.home() / "Library" / "Caches" / "normal-xcode-dd"
DD_ROOT = CACHE_ROOT / "dd"
LOCK_ROOT = CACHE_ROOT / "locks"
LOG_ROOT = CACHE_ROOT / "logs"
RESULT_ROOT = CACHE_ROOT / "results"
RUNTIME_PREFIX = "com.apple.CoreSimulator.SimRuntime.iOS-"


def repo_root() -> Path:
    return Path(os.path.realpath(Path(__file__).resolve().parent.parent))


def slug_for(root: Path, coverage: bool) -> str:
    digest = hashlib.sha256(str(root).encode("utf-8")).hexdigest()[:12]
    safe_name = re.sub(r"[^A-Za-z0-9._-]", "_", root.name) or "repo"
    suffix = "-cov" if coverage else ""
    return f"{safe_name}-{digest}{suffix}"


def ensure_dirs() -> None:
    for directory in (DD_ROOT, LOCK_ROOT, LOG_ROOT, RESULT_ROOT):
        directory.mkdir(parents=True, exist_ok=True)


def try_lock_file(path: Path) -> Optional[int]:
    fd = os.open(str(path), os.O_CREAT | os.O_RDWR, 0o644)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return fd
    except BlockingIOError:
        os.close(fd)
        return None
    except Exception:
        os.close(fd)
        raise


def acquire_lock_with_wait(path: Path, label: str, deadline: float) -> int:
    fd = try_lock_file(path)
    if fd is not None:
        return fd
    print(f"Waiting for {label} lock...", flush=True)
    while True:
        if time.monotonic() >= deadline:
            raise TimeoutError(f"Timed out waiting for {label} lock ({path})")
        time.sleep(1.0)
        fd = try_lock_file(path)
        if fd is not None:
            return fd


def derived_data_lock_path(dd_path: Path) -> Path:
    digest = hashlib.sha256(os.path.realpath(dd_path).encode("utf-8")).hexdigest()[:12]
    return LOCK_ROOT / f"dd-{digest}.lock"


def path_is_missing(path: str) -> bool:
    try:
        os.stat(path)
        return False
    except (FileNotFoundError, NotADirectoryError):
        return True
    except OSError:
        return False


def sweep_stale_derived_data(current_dd: Path) -> None:
    if not DD_ROOT.exists():
        return
    current_real = os.path.realpath(current_dd)
    for entry in DD_ROOT.iterdir():
        if not entry.is_dir():
            continue
        if os.path.realpath(entry) == current_real:
            continue
        fd = try_lock_file(derived_data_lock_path(entry))
        if fd is None:
            continue
        try:
            workspace_path: Optional[str] = None
            marker = entry / ".workspace-path"
            info_plist = entry / "info.plist"
            if info_plist.exists():
                with info_plist.open("rb") as fh:
                    info = plistlib.load(fh)
                raw_path = info.get("WorkspacePath")
                if isinstance(raw_path, str) and raw_path:
                    workspace_path = raw_path
            if workspace_path is None and marker.exists():
                raw_path = marker.read_text(encoding="utf-8", errors="replace").strip()
                if raw_path:
                    workspace_path = raw_path
            if workspace_path and path_is_missing(workspace_path):
                shutil.rmtree(entry, ignore_errors=True)
        except Exception:
            pass
        finally:
            os.close(fd)


def pid_is_alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
        return True
    except PermissionError:
        return True
    except ProcessLookupError:
        return False


def entry_owner_pid(name: str) -> Optional[int]:
    match = re.match(r"^(?:unit|ui)-\d{8}-\d{6}-(\d+)-", name)
    if not match:
        return None
    try:
        return int(match.group(1))
    except ValueError:
        return None


def prune_old_entries(directory: Path, keep: int, min_age_seconds: float = 3600.0) -> None:
    if not directory.exists():
        return
    now = time.time()
    stamped: List[Tuple[float, Path]] = []
    for entry in directory.iterdir():
        try:
            mtime = entry.stat().st_mtime
        except OSError:
            continue
        stamped.append((mtime, entry))
    stamped.sort(key=lambda item: item[0], reverse=True)
    for mtime, old in stamped[keep:]:
        if now - mtime < min_age_seconds:
            continue
        pid = entry_owner_pid(old.name)
        if pid is not None and pid_is_alive(pid):
            continue
        if old.is_dir():
            shutil.rmtree(old, ignore_errors=True)
        else:
            try:
                old.unlink()
            except OSError:
                pass


def parse_ios_version(runtime_id: str) -> Optional[Tuple[int, ...]]:
    if not runtime_id.startswith(RUNTIME_PREFIX):
        return None
    raw = runtime_id[len(RUNTIME_PREFIX) :]
    parts = raw.split("-")
    try:
        return tuple(int(p) for p in parts)
    except ValueError:
        return None


def version_label(version: Tuple[int, ...]) -> str:
    return ".".join(str(p) for p in version)


def run_simctl_json(args: Sequence[str]) -> Optional[Dict[str, object]]:
    proc = subprocess.run(
        ["xcrun", "simctl", *args, "-j"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode != 0:
        return None
    try:
        payload = json.loads(proc.stdout)
    except json.JSONDecodeError:
        return None
    return payload if isinstance(payload, dict) else None


def list_available_ios_runtimes() -> List[Tuple[int, ...]]:
    payload = run_simctl_json(["list", "runtimes", "available"])
    if not payload:
        return []
    raw_runtimes = payload.get("runtimes", [])
    if not isinstance(raw_runtimes, list):
        return []
    versions: List[Tuple[int, ...]] = []
    for item in raw_runtimes:
        if not isinstance(item, dict) or not item.get("isAvailable", False):
            continue
        version = parse_ios_version(str(item.get("identifier", "")))
        if version is not None:
            versions.append(version)
    return sorted(set(versions), reverse=True)


def list_available_iphones() -> List[Dict[str, object]]:
    payload = run_simctl_json(["list", "devices", "available"])
    if not payload:
        return []
    raw_devices = payload.get("devices", {})
    if not isinstance(raw_devices, dict):
        return []

    devices: List[Dict[str, object]] = []
    for runtime_id, entries in raw_devices.items():
        version = parse_ios_version(runtime_id)
        if version is None or not isinstance(entries, list):
            continue
        for item in entries:
            if not isinstance(item, dict) or not item.get("isAvailable", False):
                continue
            name = str(item.get("name", ""))
            device_type = str(item.get("deviceTypeIdentifier", ""))
            if "iPhone" not in name and "iPhone" not in device_type:
                continue
            udid = str(item.get("udid", ""))
            if not udid:
                continue
            devices.append(
                {
                    "name": name,
                    "udid": udid,
                    "state": str(item.get("state", "")),
                    "version": version,
                    "version_str": version_label(version),
                }
            )
    return devices


def filter_candidates(
    devices: List[Dict[str, object]],
    mode: str,
    os_filter: Optional[str],
    destination: Optional[str],
    runtimes: Optional[Sequence[Tuple[int, ...]]] = None,
) -> List[Dict[str, object]]:
    if not devices:
        return []
    if mode == "ui" and runtimes is not None and not runtimes:
        return []

    def sort_key(dev: Dict[str, object]) -> Tuple[object, ...]:
        ver = dev["version"]
        assert isinstance(ver, tuple)
        neg_ver = tuple(-p for p in ver)
        booted_rank = 0 if dev["state"] == "Booted" else 1
        return (neg_ver, booted_rank, str(dev["name"]), str(dev["udid"]))

    all_versions = set(runtimes or ()) | {d["version"] for d in devices if isinstance(d["version"], tuple)}
    newest = max(all_versions)
    pool = [d for d in devices if d["version"] == newest] if mode == "ui" else devices

    if destination:
        exact_udid = [d for d in pool if str(d["udid"]).lower() == destination.lower()]
        if os_filter:
            exact_udid = [d for d in exact_udid if matches_os_filter(str(d["version_str"]), os_filter)]
        if exact_udid:
            return exact_udid
        by_name = [d for d in pool if str(d["name"]) == destination]
        if os_filter:
            by_name = [d for d in by_name if matches_os_filter(str(d["version_str"]), os_filter)]
        return sorted(by_name, key=sort_key)

    if os_filter:
        matched = [d for d in pool if matches_os_filter(str(d["version_str"]), os_filter)]
        return sorted(matched, key=sort_key)

    if mode == "ui":
        allowed = pool
    else:
        min_major = newest[0] - 1
        allowed = [d for d in pool if isinstance(d["version"], tuple) and d["version"][0] >= min_major]
    return sorted(allowed, key=sort_key)


def matches_os_filter(version_str: str, os_filter: str) -> bool:
    return version_str == os_filter or version_str.startswith(os_filter + ".")


def acquire_simulator_lock(
    candidates: List[Dict[str, object]],
    deadline: float,
) -> Tuple[Dict[str, object], int]:
    waited = False
    while True:
        for dev in candidates:
            lock_path = LOCK_ROOT / f"sim-{dev['udid']}.lock"
            fd = try_lock_file(lock_path)
            if fd is not None:
                return dev, fd
        if time.monotonic() >= deadline:
            names = ", ".join(f"{d['name']} ({d['version_str']})" for d in candidates)
            raise TimeoutError(f"Timed out waiting for an available simulator among: {names}")
        if not waited:
            print(f"Waiting for an available simulator ({len(candidates)} in pool)...", flush=True)
            waited = True
        time.sleep(1.0)


def normalize_filters(mode: str, raw_filters: Sequence[str], run_all: bool) -> List[str]:
    target = UNIT_TARGET if mode == "unit" else UI_TARGET
    other = UI_TARGET if mode == "unit" else UNIT_TARGET

    if mode == "ui":
        if not raw_filters and not run_all:
            raise ValueError(
                "UI mode requires at least one test filter (e.g. BlockingUITests/testMethod) or --all."
            )
        if run_all and not raw_filters:
            return [UI_TARGET]
    else:
        if not raw_filters:
            return [UNIT_TARGET]

    normalized: List[str] = []
    for item in raw_filters:
        cleaned = item.strip().strip("/")
        if not cleaned:
            continue
        if cleaned == other or cleaned.startswith(other + "/"):
            raise ValueError(f"Filter '{cleaned}' belongs to {other}, not {target}.")
        if cleaned == target or cleaned.startswith(target + "/"):
            normalized.append(cleaned)
        else:
            normalized.append(f"{target}/{cleaned}")
    if not normalized:
        raise ValueError("No valid test filters provided.")
    return normalized


def identifier_from_url(url: str) -> Optional[str]:
    prefix = "test://com.apple.xcode/"
    if not url.startswith(prefix):
        return None
    rest = unquote(url[len(prefix) :])
    parts = rest.split("/", 1)
    if len(parts) < 2 or not parts[1]:
        return None
    return parts[1]


def collect_failure_messages(nodes: Sequence[Dict[str, object]], out: List[str], limit: int = 5) -> None:
    for node in nodes:
        if len(out) >= limit:
            return
        if node.get("nodeType") == "Failure Message":
            name = str(node.get("name") or "")
            if name and name not in out:
                out.append(name)
        children = node.get("children") or []
        if children:
            collect_failure_messages(children, out, limit)


def collect_test_cases(
    nodes: Sequence[Dict[str, object]],
    passed_ids: List[str],
    failed_cases: List[Tuple[str, List[str]]],
    skipped_ids: List[str],
) -> None:
    for node in nodes:
        node_type = node.get("nodeType")
        children = node.get("children") or []
        has_child_cases = any(isinstance(c, dict) and c.get("nodeType") == "Test Case" for c in children)
        if node_type == "Test Case" and not has_child_cases:
            url = str(node.get("nodeIdentifierURL") or "")
            ident = identifier_from_url(url) or str(node.get("nodeIdentifier") or node.get("name") or "")
            result = str(node.get("result") or "")
            if result == "Passed":
                passed_ids.append(ident)
            elif result == "Failed":
                messages: List[str] = []
                collect_failure_messages(children, messages)
                failed_cases.append((ident, messages))
            elif result == "Skipped":
                skipped_ids.append(ident)
            continue
        if children:
            collect_test_cases(children, passed_ids, failed_cases, skipped_ids)


def parse_xcresult(bundle_path: Path) -> Optional[Tuple[List[str], List[Tuple[str, List[str]]], List[str]]]:
    if not bundle_path.exists():
        return None
    proc = subprocess.run(
        ["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", str(bundle_path)],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode != 0:
        return None
    try:
        data = json.loads(proc.stdout)
    except json.JSONDecodeError:
        return None
    passed_ids: List[str] = []
    failed_cases: List[Tuple[str, List[str]]] = []
    skipped_ids: List[str] = []
    collect_test_cases(data.get("testNodes") or [], passed_ids, failed_cases, skipped_ids)
    return passed_ids, failed_cases, skipped_ids


def filter_matches_identifier(filter_id: str, test_id: str) -> bool:
    return test_id == filter_id or test_id.startswith(filter_id + "/")


def extract_log_errors(log_path: Path, max_lines: int = 35) -> List[str]:
    if not log_path.exists():
        return []
    lines = log_path.read_text(encoding="utf-8", errors="replace").splitlines()
    error_lines = [
        line
        for line in lines
        if ": error:" in line
        or "error: " in line
        or "** BUILD FAILED **" in line
        or "** TEST FAILED **" in line
        or "** TEST EXECUTE FAILED **" in line
    ]
    if error_lines:
        return error_lines[-max_lines:]
    return lines[-max_lines:]


def build_xcodebuild_command(
    args: argparse.Namespace,
    filters: Sequence[str],
    udid: str,
    dd_path: Path,
    result_path: Path,
) -> List[str]:
    action = "test-without-building" if args.no_build else "test"
    cmd = [
        "xcodebuild",
        action,
        "-project",
        PROJECT,
        "-scheme",
        SCHEME,
        "-destination",
        f"id={udid}",
        "-derivedDataPath",
        str(dd_path),
        "-resultBundlePath",
        str(result_path),
        "-enableCodeCoverage",
        "YES" if args.coverage else "NO",
        "-collect-test-diagnostics",
        "on-failure" if args.diagnostics else "never",
    ]
    for f in filters:
        cmd.append(f"-only-testing:{f}")
    if not args.no_build:
        cmd.extend(["COMPILER_INDEX_STORE_ENABLE=NO", "CODE_SIGNING_ALLOWED=NO"])
    return cmd


def run_xcodebuild(
    cmd: Sequence[str],
    cwd: Path,
    log_path: Path,
    pass_fds: Tuple[int, ...],
    verbose: bool,
) -> int:
    with log_path.open("w", encoding="utf-8", errors="replace") as log_fh:
        proc = subprocess.Popen(
            list(cmd),
            cwd=str(cwd),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            bufsize=1,
            pass_fds=pass_fds,
        )

        def forward_signal(signum: int, _frame: object) -> None:
            if proc.poll() is None:
                proc.send_signal(signum)

        prev_int = signal.signal(signal.SIGINT, forward_signal)
        prev_term = signal.signal(signal.SIGTERM, forward_signal)
        try:
            assert proc.stdout is not None
            for line in proc.stdout:
                log_fh.write(line)
                if verbose:
                    sys.stdout.write(line)
                    sys.stdout.flush()
            return proc.wait()
        finally:
            signal.signal(signal.SIGINT, prev_int)
            signal.signal(signal.SIGTERM, prev_term)


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Run Normal unit or UI tests with simulator and DerivedData locking.")
    parser.add_argument("mode", choices=["unit", "ui"])
    parser.add_argument("filters", nargs="*")
    parser.add_argument("--all", action="store_true", dest="run_all")
    parser.add_argument("--os", dest="os_filter")
    parser.add_argument("--destination")
    parser.add_argument("--derived-data", dest="derived_data")
    parser.add_argument(
        "--timeout",
        type=int,
        default=600,
        help="Seconds to wait for DerivedData and simulator locks (does not time out xcodebuild).",
    )
    parser.add_argument("--no-build", action="store_true", dest="no_build")
    parser.add_argument("--coverage", action="store_true")
    parser.add_argument("--diagnostics", action="store_true")
    parser.add_argument("--verbose", action="store_true")
    return parser.parse_intermixed_args(list(argv))


def print_failure_details(
    passed_ids: Sequence[str],
    failed_cases: Sequence[Tuple[str, List[str]]],
    skipped_ids: Sequence[str],
) -> None:
    print(f"Results: {len(passed_ids)} passed, {len(failed_cases)} failed, {len(skipped_ids)} skipped")
    for ident, messages in failed_cases:
        print(f"  FAILED: {ident}")
        for msg in messages:
            print(f"    {msg}")


def main(argv: Sequence[str]) -> int:
    args = parse_args(argv)
    try:
        filters = normalize_filters(args.mode, args.filters, args.run_all)
    except ValueError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    runtimes = list_available_ios_runtimes()
    if args.mode == "ui" and not runtimes:
        print(
            "ERROR: No available iOS runtimes found. If running inside a sandbox, re-run outside the sandbox.",
            file=sys.stderr,
        )
        return 2
    devices = list_available_iphones()
    if not devices:
        print(
            "ERROR: No available iOS simulators found. If running inside a sandbox, re-run outside the sandbox.",
            file=sys.stderr,
        )
        return 2

    candidates = filter_candidates(devices, args.mode, args.os_filter, args.destination, runtimes)
    if not candidates:
        eligible = filter_candidates(devices, "ui", None, None, runtimes) if args.mode == "ui" else devices
        if eligible:
            available = ", ".join(sorted({f"{d['name']} (iOS {d['version_str']})" for d in eligible}))
        elif args.mode == "ui" and runtimes:
            available = f"none on newest installed runtime (iOS {version_label(runtimes[0])})"
        else:
            available = "none"
        print(
            f"ERROR: No matching iPhone simulator found for mode={args.mode} os={args.os_filter} destination={args.destination}. "
            f"Available: {available}",
            file=sys.stderr,
        )
        return 2

    root = repo_root()
    dd_fd: Optional[int] = None
    sim_fd: Optional[int] = None
    try:
        ensure_dirs()
        dd_path = Path(os.path.realpath(args.derived_data)) if args.derived_data else (DD_ROOT / slug_for(root, args.coverage))

        sweep_stale_derived_data(dd_path)
        prune_old_entries(LOG_ROOT, keep=30)
        prune_old_entries(RESULT_ROOT, keep=10)

        deadline = time.monotonic() + max(1, args.timeout)
        dd_lock_path = derived_data_lock_path(dd_path)
        dd_fd = acquire_lock_with_wait(dd_lock_path, f"DerivedData ({dd_path.name})", deadline)
        dd_path.mkdir(parents=True, exist_ok=True)
        (dd_path / ".workspace-path").write_text(str(root), encoding="utf-8")
        sim, sim_fd = acquire_simulator_lock(candidates, deadline)

        stamp = time.strftime("%Y%m%d-%H%M%S")
        run_id = f"{stamp}-{os.getpid()}-{int(time.time() * 1000) % 1000:03d}"
        log_path = LOG_ROOT / f"{args.mode}-{run_id}.log"
        result_path = RESULT_ROOT / f"{args.mode}-{run_id}.xcresult"

        sim_desc = f"{sim['name']} (iOS {sim['version_str']}, {sim['udid']})"
        print(f"Running {args.mode} tests on {sim_desc}: {' '.join(filters)}", flush=True)

        cmd = build_xcodebuild_command(args, filters, str(sim["udid"]), dd_path, result_path)
        t0 = time.monotonic()
        rc = run_xcodebuild(cmd, root, log_path, (dd_fd, sim_fd), args.verbose)
        elapsed = time.monotonic() - t0

        parsed = parse_xcresult(result_path)
        if rc != 0:
            print(f"FAIL ({args.mode}) on {sim_desc} in {elapsed:.1f}s [exit {rc}]")
            if parsed is not None:
                passed_ids, failed_cases, skipped_ids = parsed
                print_failure_details(passed_ids, failed_cases, skipped_ids)
            if parsed is None or not parsed[1]:
                for line in extract_log_errors(log_path):
                    print(f"  {line}")
            print(f"Log: {log_path}")
            if result_path.exists():
                print(f"Result bundle: {result_path}")
            return rc

        if parsed is None:
            print(f"FAIL ({args.mode}) on {sim_desc} in {elapsed:.1f}s: could not read test results from {result_path}")
            print(f"Log: {log_path}")
            return 1

        passed_ids, failed_cases, skipped_ids = parsed
        unmatched = [f for f in filters if not any(filter_matches_identifier(f, tid) for tid in passed_ids)]

        if failed_cases or unmatched or not passed_ids:
            print(f"FAIL ({args.mode}) on {sim_desc} in {elapsed:.1f}s")
            print_failure_details(passed_ids, failed_cases, skipped_ids)
            for f in unmatched:
                hint = ""
                if args.mode == "unit" and f.count("/") >= 2 and not f.endswith(")"):
                    hint = " (Swift Testing method filters require a parameter list, e.g. '()' or '(_:)')"
                print(f"  UNMATCHED FILTER (0 passed tests): {f}{hint}")
            print(f"Log: {log_path}")
            print(f"Result bundle: {result_path}")
            return 1

        if not args.coverage:
            shutil.rmtree(result_path, ignore_errors=True)
        print(
            f"PASS ({args.mode}) on {sim_desc}: {len(passed_ids)} passed, {len(skipped_ids)} skipped in {elapsed:.1f}s"
        )
        print(f"Log: {log_path}")
        if args.coverage and result_path.exists():
            print(f"Result bundle: {result_path}")
        return 0
    except PermissionError as exc:
        print(
            f"ERROR: Cannot access cache or DerivedData directory ({exc}). If running inside a sandbox, re-run outside the sandbox.",
            file=sys.stderr,
        )
        return 2
    except TimeoutError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 124
    finally:
        if sim_fd is not None:
            os.close(sim_fd)
        if dd_fd is not None:
            os.close(dd_fd)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
