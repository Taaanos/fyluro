"""Shared stdlib-only helpers for Fyluro Python E2E scripts."""

import hashlib
import json
import tempfile
import time
from pathlib import Path
from typing import Any, Dict, List, Sequence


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


def parse_final_json(output: str, stderr: str = "") -> dict:
    lines = output.splitlines()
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
    raise AssertionError(f"unable to parse fyluro JSON summary\nstdout:\n{output}\nstderr:\n{stderr}")


def parse_ndjson_events(path: Path) -> List[dict]:
    events: List[dict] = []
    with path.open(encoding="utf-8") as handle:
        for line_number, line in enumerate(handle, start=1):
            line = line.strip()
            if not line:
                continue
            try:
                events.append(json.loads(line))
            except json.JSONDecodeError as error:
                raise AssertionError(f"malformed receipt JSON at {path}:{line_number}: {error}") from error
    return events


def summary_event(events: Sequence[dict]) -> dict:
    for event in reversed(events):
        if event.get("event_type") == "SUMMARY":
            return event["data"]
    raise AssertionError("missing SUMMARY event in receipt")


def find_event_data(events: Sequence[dict], event_type: str) -> Dict[str, Any]:
    for event in events:
        if event.get("event_type") == event_type:
            data = event.get("data")
            if isinstance(data, dict):
                return data
    raise AssertionError(f"missing {event_type} event in receipt")


def library_files(dest: Path) -> Dict[str, Path]:
    files: Dict[str, Path] = {}
    for path in dest.rglob("*"):
        if not path.is_file():
            continue
        relative = path.relative_to(dest)
        if relative.parts[0] in {"_ingest_receipts", "_ingest_staging"}:
            continue
        files[str(relative)] = path
    return files


def wait_for_receipt_file(receipts_dir: Path, timeout_seconds: float, poll_interval: float = 0.05) -> Path:
    deadline = time.monotonic() + timeout_seconds
    while time.monotonic() < deadline:
        receipts = sorted(receipts_dir.glob("*.ndjson"))
        if receipts:
            return receipts[0]
        time.sleep(poll_interval)
    raise AssertionError(f"timed out waiting for receipt file in {receipts_dir}")


def wait_for_verified_before_commit(
    receipt_path: Path,
    timeout_seconds: float,
    poll_interval: float = 0.05,
) -> None:
    deadline = time.monotonic() + timeout_seconds
    while time.monotonic() < deadline:
        content = receipt_path.read_text(encoding="utf-8", errors="ignore")
        if '"event_type":"FILE_VERIFIED"' in content and '"event_type":"FILE_COMMIT_STARTED"' not in content:
            return
        time.sleep(poll_interval)
    raise AssertionError("timed out waiting for FILE_VERIFIED before commit")


def assert_touched_paths(
    summary_payload: dict,
    dest: Path,
    source: Path,
    *,
    require_written_final_files: bool = False,
    require_written_receipt_files: bool = False,
) -> None:
    touched = summary_payload["touched_paths"]
    dest_root = dest.resolve()
    source_root = source.resolve()
    receipt_fallback_root = (Path(tempfile.gettempdir()) / "fyluro" / "_ingest_receipts").resolve()

    if require_written_final_files and not touched.get("written_final_files"):
        raise AssertionError("touched_paths.written_final_files must be non-empty")
    if require_written_receipt_files and not touched.get("written_receipt_files"):
        raise AssertionError("touched_paths.written_receipt_files must be non-empty")

    def inside(value: str, root: Path) -> bool:
        # Path.is_relative_to compares whole components; startswith would accept "<dest>-sibling".
        return Path(value).resolve().is_relative_to(root)

    for key in [
        "created_directories",
        "planned_final_files",
        "planned_staging_files",
        "written_final_files",
        "written_staging_files",
        "deleted_paths",
    ]:
        for value in touched.get(key, []):
            if not inside(value, dest_root):
                raise AssertionError(f"{key} escaped destination root: {value}")
            if inside(value, source_root):
                raise AssertionError(f"{key} touched source root: {value}")

    for move_key in ["move_operations", "planned_move_operations"]:
        for entry in touched.get(move_key, []):
            if not inside(entry["from"], dest_root) or not inside(entry["to"], dest_root):
                raise AssertionError(f"{move_key} escaped destination root: {entry}")

    for receipt_path in touched.get("written_receipt_files", []):
        if inside(receipt_path, dest_root):
            continue
        if inside(receipt_path, receipt_fallback_root):
            continue
        raise AssertionError(f"receipt write escaped allowed roots: {receipt_path}")


def assert_destination_only_writes(
    before: Dict[str, Dict[str, object]],
    after: Dict[str, Dict[str, object]],
    scenario_root: Path,
    dest: Path,
    *,
    context: str = "writes",
) -> None:
    changed = [
        key
        for key in set(before.keys()) | set(after.keys())
        if before.get(key) != after.get(key)
    ]

    escaped = [
        relative_path
        for relative_path in changed
        if not (scenario_root / relative_path).is_relative_to(dest)
    ]

    if escaped:
        raise AssertionError(f"{context} escaped destination root inside scenario workspace: {escaped}")
