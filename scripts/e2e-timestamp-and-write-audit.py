#!/usr/bin/env python3

import argparse
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Iterable, List, Optional, Sequence, Tuple

from e2e_common import (
    assert_destination_only_writes,
    assert_touched_paths,
    file_manifest,
    parse_final_json,
    parse_ndjson_events,
    summary_event,
)


NANOSECONDS_PER_SECOND = 1_000_000_000
TIMESTAMP_TOLERANCE_NS = NANOSECONDS_PER_SECOND


def run_fyluro(binary: Path, source: Path, dest: Path) -> dict:
    args = [str(binary), "--source", str(source), "--dest", str(dest), "--json"]
    result = subprocess.run(args, capture_output=True, text=True)
    if result.returncode != 0:
        raise AssertionError(
            f"fyluro failed with exit code {result.returncode}\nstdout:\n{result.stdout}\nstderr:\n{result.stderr}"
        )
    return parse_final_json(result.stdout, result.stderr)


def committed_events(events: Iterable[dict]) -> List[dict]:
    committed: List[dict] = []
    for event in events:
        if event.get("event_type") != "FILE_COMMITTED":
            continue
        data = event.get("data", {})
        if event.get("phase") == "commit" and data.get("verified") is True:
            committed.append(event)
    return committed


def stat_birthtime_ns(path: Path) -> Optional[int]:
    stat = path.stat()
    birthtime = getattr(stat, "st_birthtime", None)
    if birthtime is None:
        return None
    return int(birthtime * NANOSECONDS_PER_SECOND)


def assert_timestamp_preservation(
    events: Sequence[dict],
    source_root: Path,
    dest_root: Path,
    expected_committed_count: int,
    require_distinct_birthtime: bool = False,
) -> Tuple[int, int, int]:
    committed = committed_events(events)
    if not committed:
        raise AssertionError("missing committed files in receipt")
    if len(committed) != expected_committed_count:
        raise AssertionError(
            f"committed event count mismatch: expected={expected_committed_count}, actual={len(committed)}"
        )

    comparable_birthtime_count = 0
    preserved_birthtime_count = 0
    distinct_birthtime_count = 0

    for event in committed:
        data = event["data"]
        rel_source = data["path"]
        rel_final = data["final_path"]
        if rel_source.startswith("/") or rel_final.startswith("/"):
            raise AssertionError(f"FILE_COMMITTED paths must be relative: {data}")
        source_path = source_root / rel_source
        final_path = dest_root / rel_final

        if not source_path.exists():
            raise AssertionError(f"committed event referenced missing source file: {source_path}")
        if not final_path.exists():
            raise AssertionError(f"committed event referenced missing final file: {final_path}")

        source_stat = source_path.stat()
        final_stat = final_path.stat()
        mtime_delta = abs(source_stat.st_mtime_ns - final_stat.st_mtime_ns)
        if mtime_delta > TIMESTAMP_TOLERANCE_NS:
            raise AssertionError(
                f"mtime mismatch exceeds tolerance for {final_path}: "
                f"source={source_stat.st_mtime_ns} final={final_stat.st_mtime_ns}"
            )

        source_birthtime_ns = stat_birthtime_ns(source_path)
        final_birthtime_ns = stat_birthtime_ns(final_path)
        if source_birthtime_ns is None or final_birthtime_ns is None:
            continue

        comparable_birthtime_count += 1
        birthtime_delta = abs(source_birthtime_ns - final_birthtime_ns)
        if birthtime_delta > TIMESTAMP_TOLERANCE_NS:
            raise AssertionError(
                f"birthtime mismatch exceeds tolerance for {final_path}: "
                f"source={source_birthtime_ns} final={final_birthtime_ns}"
            )
        preserved_birthtime_count += 1

        if abs(source_stat.st_mtime_ns - source_birthtime_ns) > TIMESTAMP_TOLERANCE_NS:
            distinct_birthtime_count += 1

    if require_distinct_birthtime and comparable_birthtime_count > 0 and distinct_birthtime_count == 0:
        raise AssertionError("expected at least one source file with distinct birthtime vs mtime")

    return len(committed), comparable_birthtime_count, preserved_birthtime_count


def count_expected_source_files(source: Path) -> int:
    count = 0
    for item in source.rglob("*"):
        if not item.is_file():
            continue
        rel_parts = item.relative_to(source).parts
        if any(part.startswith(".") for part in rel_parts):
            continue
        count += 1
    return count


def execute_source(
    binary: Path,
    source: Path,
    scenario_root: Path,
    require_distinct_birthtime: bool = False,
) -> None:
    dest = scenario_root / "dest"
    dest.mkdir(parents=True, exist_ok=True)

    outside_file = scenario_root / "outside-sentinel.txt"
    outside_file.write_text("outside sentinel\n", encoding="utf-8")
    sibling_dir = scenario_root / "sibling"
    sibling_dir.mkdir(parents=True, exist_ok=True)
    (sibling_dir / "sibling-sentinel.txt").write_text("sibling sentinel\n", encoding="utf-8")

    expected_committed_count = count_expected_source_files(source)
    source_before = file_manifest(source)
    scenario_before = file_manifest(scenario_root)

    summary = run_fyluro(binary, source, dest)
    if summary.get("status") != "completed":
        raise AssertionError(f"{source.name} run did not complete: {summary}")
    if summary.get("status_label") != "VERIFIED":
        raise AssertionError(f"{source.name} run did not report VERIFIED")
    if summary.get("counts", {}).get("errors") != 0:
        raise AssertionError(f"{source.name} run reported non-zero errors")
    if summary.get("counts", {}).get("committed") != expected_committed_count:
        raise AssertionError(
            f"{source.name} committed count mismatch: expected={expected_committed_count}, "
            f"actual={summary.get('counts', {}).get('committed')}"
        )

    receipt_path = Path(summary["receipt"]["path"])
    if not receipt_path.exists():
        raise AssertionError(f"{source.name} missing receipt: {receipt_path}")

    events = parse_ndjson_events(receipt_path)
    receipt_summary = summary_event(events)
    assert_touched_paths(
        receipt_summary,
        dest,
        source,
        require_written_receipt_files=True,
    )

    committed_count, birthtime_comparable, birthtime_preserved = assert_timestamp_preservation(
        events,
        source_root=source,
        dest_root=dest,
        expected_committed_count=expected_committed_count,
        require_distinct_birthtime=require_distinct_birthtime,
    )
    scenario_after = file_manifest(scenario_root)
    assert_destination_only_writes(scenario_before, scenario_after, scenario_root, dest)

    source_after = file_manifest(source)
    if source_before != source_after:
        raise AssertionError(f"{source.name} source fixture changed during run")

    print(
        f"[pass] {source.name}: committed={committed_count}, "
        f"birthtime_comparable={birthtime_comparable}, birthtime_preserved={birthtime_preserved}"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description="Run timestamp-preservation and destination-write-audit E2E checks.")
    parser.add_argument("--binary", required=True, help="Path to the fyluro binary.")
    parser.add_argument("--repo-root", required=True, help="Repository root.")
    args = parser.parse_args()

    repo_root = Path(args.repo_root).resolve()
    binary = Path(args.binary).resolve()
    testing_root = repo_root / "Tests" / "TestingDirs"

    sources = [
        testing_root / "SD_CARD1",
        testing_root / "SD_CARD2",
    ]
    for source in sources:
        if not source.is_dir():
            raise AssertionError(f"missing source fixture: {source}")

    with tempfile.TemporaryDirectory(prefix="fyluro-e2e-ts-write-audit-") as workdir:
        work_root = Path(workdir)
        for source in sources:
            execute_source(binary=binary, source=source, scenario_root=work_root / source.name.lower())

        distinct_source = work_root / "distinct_birthtime_source"
        distinct_dcim = distinct_source / "DCIM"
        distinct_dcim.mkdir(parents=True, exist_ok=True)
        distinct_file = distinct_dcim / "IMG_BIRTHTIME.JPG"
        shutil.copy2(testing_root / "SD_CARD2" / "DCIM" / "100GOPRO" / "G0010044.JPG", distinct_file)
        birth_ts = 1_600_000_000
        mtime_ts = 1_700_000_000
        os.utime(distinct_file, (birth_ts, birth_ts))
        os.utime(distinct_file, (mtime_ts, mtime_ts))
        execute_source(
            binary=binary,
            source=distinct_source,
            scenario_root=work_root / "distinct_birthtime",
            require_distinct_birthtime=True,
        )

    print("Timestamp preservation and destination write-audit E2E checks passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
