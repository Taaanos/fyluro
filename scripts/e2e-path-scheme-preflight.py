#!/usr/bin/env python3

import argparse
import hashlib
import json
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Dict, List


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def file_manifest(root: Path) -> Dict[str, Dict[str, object]]:
    manifest: Dict[str, Dict[str, object]] = {}
    for path in sorted(item for item in root.rglob("*") if item.is_file()):
        stat = path.stat()
        manifest[str(path.relative_to(root))] = {
            "sha256": sha256_file(path),
            "size": stat.st_size,
            "mtime_ns": stat.st_mtime_ns,
        }
    return manifest


def run_fyluro(binary: Path, args: List[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run([str(binary)] + args, capture_output=True, text=True)


def parse_cli_json_summary(result: subprocess.CompletedProcess[str]) -> Dict[str, object]:
    lines = result.stdout.splitlines()
    for index, line in enumerate(lines):
        if not line.lstrip().startswith("{"):
            continue
        candidate = "\n".join(lines[index:])
        try:
            parsed = json.loads(candidate)
            if isinstance(parsed, dict):
                return parsed
        except json.JSONDecodeError:
            continue
    raise AssertionError(f"unable to parse fyluro JSON summary\nstdout:\n{result.stdout}\nstderr:\n{result.stderr}")


def read_receipt_events(receipt_path: Path) -> List[Dict[str, object]]:
    events: List[Dict[str, object]] = []
    for line in receipt_path.read_text(encoding="utf-8").splitlines():
        if line.strip():
            events.append(json.loads(line))
    return events


def find_event_data(events: List[Dict[str, object]], event_type: str) -> Dict[str, object]:
    for event in events:
        if event.get("event_type") == event_type:
            data = event.get("data")
            if isinstance(data, dict):
                return data
    raise AssertionError(f"missing {event_type} event in receipt")


def main() -> int:
    parser = argparse.ArgumentParser(description="Run CLI path-scheme preflight E2E checks (ST-24).")
    parser.add_argument("--binary", required=True, help="Path to the fyluro binary.")
    parser.add_argument("--repo-root", required=True, help="Repository root.")
    args = parser.parse_args()

    repo_root = Path(args.repo_root).resolve()
    binary = Path(args.binary).resolve()
    source_fixture = repo_root / "Tests" / "TestingDirs" / "SD_CARD1"
    if not source_fixture.is_dir():
        raise AssertionError(f"missing source fixture: {source_fixture}")

    # Case 1: --help exposes path scheme flags and override flag.
    help_proc = run_fyluro(binary, ["--help"])
    if help_proc.returncode != 0:
        raise AssertionError(f"--help failed (rc={help_proc.returncode}): {help_proc.stderr}")
    for flag in [
        "--path-chronological",
        "--path-no-camera",
        "--path-split-raw",
        "--allow-path-scheme-change",
    ]:
        if flag not in help_proc.stdout:
            raise AssertionError(f"missing {flag} in --help output:\n{help_proc.stdout}")
    print("[pass] --help exposes path-scheme and override flags")

    default_scheme = "YYYY/YYYYMM/<Camera>/<Photos|Videos>/<filename> ; _unsorted/<Camera>/<Photos|Videos>/<filename>"
    alt_scheme = "YYYY/MM/<Photos|Videos>/<filename> ; _unsorted/<Photos|Videos>/<filename>"
    alt_flags = ["--path-chronological", "YYYY/MM", "--path-no-camera"]

    with tempfile.TemporaryDirectory(prefix="fyluro-e2e-path-scheme-") as workdir:
        root = Path(workdir)
        source_clone = root / "source"
        dest = root / "dest"
        shutil.copytree(source_fixture, source_clone)
        dest.mkdir(parents=True, exist_ok=True)

        # Case 2: Baseline ingest with default scheme succeeds.
        run1 = run_fyluro(binary, ["--source", str(source_clone), "--dest", str(dest), "--json"])
        if run1.returncode != 0:
            raise AssertionError(f"baseline run failed:\nstdout:\n{run1.stdout}\nstderr:\n{run1.stderr}")
        print("[pass] baseline ingest with default scheme succeeded")

        # Case 3: Mismatched real run rejects with exit 1 and writes nothing.
        source_before = file_manifest(source_clone)
        dest_before = file_manifest(dest)
        blocked = run_fyluro(binary, ["--source", str(source_clone), "--dest", str(dest)] + alt_flags)
        if blocked.returncode != 1:
            raise AssertionError(
                f"expected exit 1 on mismatched real run, got {blocked.returncode}\nstdout:\n{blocked.stdout}\nstderr:\n{blocked.stderr}"
            )
        for text in [
            "YYYY/YYYYMM › Camera › Photos/Videos",
            "YYYY/MM › Photos/Videos",
            "--allow-path-scheme-change",
        ]:
            if text not in blocked.stderr:
                raise AssertionError(f"missing '{text}' in blocked stderr:\n{blocked.stderr}")
        if file_manifest(source_clone) != source_before:
            raise AssertionError("I-1 violated: blocked run changed source")
        if file_manifest(dest) != dest_before:
            raise AssertionError("I-9 violated: blocked run wrote to destination")
        print("[pass] mismatched real run rejected with exit 1 and zero writes")

        # Case 4: Mismatched dry run warns, records mismatch fields, and keeps archive scheme unchanged.
        dry = run_fyluro(
            binary,
            ["--source", str(source_clone), "--dest", str(dest), "--dry-run", "--json"] + alt_flags,
        )
        if dry.returncode != 0:
            raise AssertionError(f"dry run failed (rc={dry.returncode}):\nstdout:\n{dry.stdout}\nstderr:\n{dry.stderr}")
        if "warning: destination path scheme mismatch" not in dry.stderr:
            raise AssertionError(f"missing dry-run warning in stderr:\n{dry.stderr}")
        dry_json = parse_cli_json_summary(dry)
        if dry_json.get("path_scheme_mismatch") is not True or dry_json.get("archive_path_scheme") != default_scheme:
            raise AssertionError(f"unexpected dry-run JSON mismatch fields: {dry_json}")
        dry_events = read_receipt_events(Path(dry_json["receipt"]["path"]))
        dry_started = find_event_data(dry_events, "SESSION_STARTED")
        dry_summary = find_event_data(dry_events, "SUMMARY")
        if dry_started.get("path_scheme_mismatch") is not True or dry_started.get("archive_path_scheme") != default_scheme:
            raise AssertionError(f"missing mismatch fields in dry-run SESSION_STARTED: {dry_started}")
        if dry_summary.get("path_scheme_mismatch") is not True or dry_summary.get("archive_path_scheme") != default_scheme:
            raise AssertionError(f"missing mismatch fields in dry-run SUMMARY: {dry_summary}")

        still_blocked = run_fyluro(binary, ["--source", str(source_clone), "--dest", str(dest)] + alt_flags)
        if still_blocked.returncode != 1:
            raise AssertionError("dry run unexpectedly changed the archive scheme")
        print("[pass] mismatched dry run warned and kept archive scheme unchanged")

        # Ensure next receipt has a strictly newer whole-second timestamp.
        time.sleep(1.1)

        # Case 5: Overridden real run succeeds and updates the latest qualifying scheme.
        override = run_fyluro(
            binary,
            ["--source", str(source_clone), "--dest", str(dest), "--allow-path-scheme-change", "--json"] + alt_flags,
        )
        if override.returncode != 0:
            raise AssertionError(f"override run failed (rc={override.returncode}):\nstdout:\n{override.stdout}\nstderr:\n{override.stderr}")
        override_json = parse_cli_json_summary(override)
        if override_json.get("path_scheme_override") is not True or override_json.get("previous_path_scheme") != default_scheme:
            raise AssertionError(f"unexpected override JSON fields: {override_json}")
        override_events = read_receipt_events(Path(override_json["receipt"]["path"]))
        override_started = find_event_data(override_events, "SESSION_STARTED")
        override_summary = find_event_data(override_events, "SUMMARY")
        if override_started.get("path_scheme_override") is not True or override_started.get("previous_path_scheme") != default_scheme:
            raise AssertionError(f"missing override fields in SESSION_STARTED: {override_started}")
        if override_summary.get("path_scheme_override") is not True or override_summary.get("previous_path_scheme") != default_scheme:
            raise AssertionError(f"missing override fields in SUMMARY: {override_summary}")

        # Follow-up with the new scheme runs without override.
        followup = run_fyluro(binary, ["--source", str(source_clone), "--dest", str(dest)] + alt_flags)
        if followup.returncode != 0:
            raise AssertionError(f"follow-up run with new scheme failed:\nstdout:\n{followup.stdout}\nstderr:\n{followup.stderr}")

        # Switching back to the default scheme blocks and prints exact matching flags.
        switch_back = run_fyluro(binary, ["--source", str(source_clone), "--dest", str(dest)])
        if switch_back.returncode != 1:
            raise AssertionError(f"expected exit 1 switching back to default scheme, got {switch_back.returncode}")
        for text in [
            "--path-chronological YYYY/MM --path-no-camera",
            "earlier archive receipts also contain another scheme",
        ]:
            if text not in switch_back.stderr:
                raise AssertionError(f"missing '{text}' in switch-back stderr:\n{switch_back.stderr}")
        if alt_scheme not in override_started.get("path_scheme", ""):
            raise AssertionError(f"unexpected path_scheme in override receipt: {override_started}")
        print("[pass] override recorded fields, updated latest scheme, and flagged history on switch-back")

    print("CLI path-scheme preflight E2E checks passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
