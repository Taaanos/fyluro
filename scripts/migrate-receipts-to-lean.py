#!/usr/bin/env python3
"""One-off migration script: convert pre-ST-29 Fyluro NDJSON receipts to lean format.

Preserves originals as backups and keeps ADR-010 (path-scheme preflight) and
ADR-012 (library hash history) evidence intact.
"""

import argparse
import json
import os
import posixpath
import shutil
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

DEFAULT_BACKUP_DIR_NAME = "_pre_st29_backup"
REMOVED_EVENT_TYPES = {
    "SCAN_PROGRESS",
    "SCAN_FILE_LIST",
    "PLAN_PROGRESS",
    "DIR_CREATED",
    "FILE_COPY_STARTED",
    "FILE_COPIED",
    "FILE_VERIFY_STARTED",
    "FILE_VERIFIED",
    "FILE_COMMIT_STARTED",
}
LEAN_TOUCHED_PATHS_KEYS = {"created_directories", "deleted_paths", "written_receipt_files"}


@dataclass
class FileMigrationResult:
    path: Path
    status: str  # "migrated", "would_migrate", "skipped_lean", "error"
    before_bytes: int = 0
    after_bytes: int = 0
    before_lines: int = 0
    after_lines: int = 0
    message: str = ""


def _strip_private_prefix(parts: List[str]) -> List[str]:
    if len(parts) >= 2 and parts[0] == "/" and parts[1] == "private":
        return ["/"] + parts[2:]
    return parts


def _split_posix_components(path: str) -> List[str]:
    normalized = posixpath.normpath(path)
    if normalized == "/":
        return ["/"]
    if normalized.startswith("/"):
        return ["/"] + [p for p in normalized[1:].split("/") if p]
    return [p for p in normalized.split("/") if p]


def rel_to_root(path: Optional[str], root: Optional[str]) -> Optional[str]:
    """Convert an absolute path under root to a POSIX relative path (mirrors LibraryPathNormalizer)."""
    if not path or not isinstance(path, str):
        return path
    if not path.startswith("/"):
        return path
    if not root or not isinstance(root, str) or not root.startswith("/"):
        return path

    path_parts = _strip_private_prefix(_split_posix_components(path))
    root_parts = _strip_private_prefix(_split_posix_components(root))
    if not root_parts or len(path_parts) <= len(root_parts):
        return path

    for p_part, r_part in zip(path_parts[: len(root_parts)], root_parts):
        if p_part.casefold() != r_part.casefold():
            return path

    rel_parts = path_parts[len(root_parts) :]
    if not rel_parts or any(p in ("", ".", "..") for p in rel_parts):
        return path
    return "/".join(rel_parts)


def find_receipt_files(paths: Sequence[str]) -> List[Path]:
    found: List[Path] = []
    for raw in paths:
        root = Path(raw).expanduser()
        if not root.exists():
            print(f"warning: path does not exist, skipping: {root}", file=sys.stderr)
            continue
        if root.is_file() and root.suffix.lower() == ".ndjson":
            if not root.name.startswith("."):
                found.append(root)
            continue
        if root.name == "_ingest_receipts" and root.is_dir():
            for candidate in sorted(root.glob("*.ndjson")):
                if candidate.is_file() and not candidate.name.startswith("."):
                    found.append(candidate)
            continue
        for receipts_dir in sorted(root.rglob("_ingest_receipts")):
            if not receipts_dir.is_dir():
                continue
            if DEFAULT_BACKUP_DIR_NAME in receipts_dir.parts:
                continue
            for candidate in sorted(receipts_dir.glob("*.ndjson")):
                if candidate.is_file() and not candidate.name.startswith("."):
                    found.append(candidate)

    seen = set()
    unique: List[Path] = []
    for item in found:
        resolved = item.resolve()
        if resolved not in seen:
            seen.add(resolved)
            unique.append(item)
    return unique


def is_already_lean(events: Sequence[Dict[str, Any]]) -> bool:
    for event in events:
        event_type = event.get("event_type")
        data = event.get("data", {})
        if not isinstance(data, dict):
            continue
        if event_type in REMOVED_EVENT_TYPES:
            return False
        if event_type == "PLAN_COMPUTED" and "files" in data:
            return False
        if event_type == "SUMMARY":
            if any(k in data for k in ("per_file_outcomes", "analysis", "resume_hook")):
                return False
            touched = data.get("touched_paths")
            if isinstance(touched, dict) and set(touched.keys()) != LEAN_TOUCHED_PATHS_KEYS:
                return False
        if event_type == "SESSION_FINISHED" and "resume_hook" in data:
            return False
        if event_type in ("FILE_COMMITTED", "DUPLICATE_SKIPPED"):
            if "hash_sha256_source" in data or "executed" in data:
                return False
            final_path = data.get("final_path")
            dup_path = data.get("duplicate_of_path")
            if isinstance(final_path, str) and final_path.startswith("/"):
                return False
            if isinstance(dup_path, str) and dup_path.startswith("/"):
                return False
    return True


def parse_ndjson_lines(raw_text: str) -> Tuple[Optional[List[Dict[str, Any]]], bool, Optional[str]]:
    """Parse NDJSON lines.

    Returns (events, had_truncated_tail, error_message).
    Corrupt non-final lines (or lines after SESSION_FINISHED) return an error.
    """
    raw_lines = [line.strip() for line in raw_text.splitlines() if line.strip()]
    if not raw_lines:
        return None, False, "empty receipt"

    events: List[Dict[str, Any]] = []
    saw_session_finished = False
    had_truncated_tail = False
    last_index = len(raw_lines) - 1

    for idx, line in enumerate(raw_lines):
        try:
            obj = json.loads(line)
        except json.JSONDecodeError as exc:
            if idx == last_index and not saw_session_finished:
                had_truncated_tail = True
                break
            return None, False, f"corrupt JSON at line {idx + 1}: {exc}"
        if not isinstance(obj, dict) or "event_type" not in obj:
            if idx == last_index and not saw_session_finished:
                had_truncated_tail = True
                break
            return None, False, f"missing event_type at line {idx + 1}"
        if obj.get("event_type") == "SESSION_FINISHED":
            saw_session_finished = True
        events.append(obj)

    if not events:
        return None, False, "no valid JSON events"
    return events, had_truncated_tail, None


def _staging_session_rel(session_id: str, candidates: Sequence[Optional[str]], dest_root: Optional[str]) -> str:
    fallback = f"_ingest_staging/{session_id}"
    for raw in candidates:
        rel = rel_to_root(raw, dest_root)
        if not rel or rel.startswith("/"):
            continue
        parts = rel.split("/")
        if len(parts) >= 2 and parts[0] == "_ingest_staging":
            return f"{parts[0]}/{parts[1]}"
    return fallback


def _transform_warning_entry(entry: Dict[str, Any], source_root: Optional[str], dest_root: Optional[str]) -> Dict[str, Any]:
    out = dict(entry)
    out.pop("source_path", None)
    if "path" in out:
        out["path"] = rel_to_root(out["path"], source_root)
    if "final_path" in out:
        out["final_path"] = rel_to_root(out["final_path"], dest_root)
    return out


def convert_events(events: Sequence[Dict[str, Any]]) -> List[Dict[str, Any]]:
    started = next((e for e in events if e.get("event_type") == "SESSION_STARTED"), events[0])
    started_data = started.get("data", {}) if isinstance(started.get("data"), dict) else {}
    session_id = str(started.get("session_id", ""))
    source_root = started_data.get("source") if isinstance(started_data.get("source"), str) else None
    dest_root = started_data.get("destination") if isinstance(started_data.get("destination"), str) else None
    dry_run = bool(started_data.get("dry_run", False))

    # Pre-scan copy, verify, and commit metadata for phase-level synthesis.
    copied_count = 0
    copied_bytes = 0
    verified_count = 0
    verify_failed = False
    last_verified_timestamp: Optional[str] = None
    last_verified_index: Optional[int] = None
    failed_verify_by_path: Dict[str, Dict[str, Any]] = {}
    commit_started_count = 0
    first_commit_started_timestamp: Optional[str] = None
    first_commit_started_index: Optional[int] = None
    staging_candidates: List[Optional[str]] = []

    for idx, event in enumerate(events):
        et = event.get("event_type")
        phase = event.get("phase")
        data = event.get("data", {})
        if not isinstance(data, dict):
            continue

        if "staging_path" in data:
            staging_candidates.append(data.get("staging_path"))

        if et == "FILE_COPIED" and data.get("executed") is True and data.get("status") == "copied_to_staging":
            copied_count += 1
            if isinstance(data.get("bytes"), (int, float)) and not isinstance(data.get("bytes"), bool):
                copied_bytes += int(data["bytes"])
        elif et == "FILE_VERIFIED" and data.get("executed") is True:
            if data.get("outcome") == "verified" and data.get("hash_match") is True:
                verified_count += 1
                last_verified_timestamp = event.get("timestamp")
                last_verified_index = idx
            elif data.get("outcome") == "failed" or data.get("status") == "failed":
                verify_failed = True
                rel_path = rel_to_root(data.get("path"), source_root)
                if isinstance(rel_path, str):
                    failed_verify_by_path[rel_path] = data
        elif et == "FILE_COMMIT_STARTED" and phase == "commit" and data.get("executed") is True:
            commit_started_count += 1
            if first_commit_started_timestamp is None:
                first_commit_started_timestamp = event.get("timestamp")
                first_commit_started_index = idx

    staging_session_rel = _staging_session_rel(session_id, staging_candidates, dest_root)
    should_emit_verify_completed = (
        not dry_run and copied_count > 0 and verified_count > 0 and not verify_failed
    )
    should_emit_commit_started = not dry_run and commit_started_count > 0

    emitted_verify_completed = False
    emitted_commit_started = False
    output: List[Dict[str, Any]] = []

    def make_event(base_event: Dict[str, Any], event_type: str, phase: str, data: Dict[str, Any], timestamp: Optional[str] = None) -> Dict[str, Any]:
        return {
            "session_id": base_event.get("session_id", session_id),
            "event_index": 0,  # assigned below
            "timestamp": timestamp if timestamp is not None else base_event.get("timestamp", ""),
            "event_type": event_type,
            "phase": phase,
            "data": data,
        }

    def maybe_emit_verify_completed(ref_event: Dict[str, Any]) -> None:
        nonlocal emitted_verify_completed
        if should_emit_verify_completed and not emitted_verify_completed:
            emitted_verify_completed = True
            output.append(make_event(
                ref_event,
                "VERIFY_COMPLETED",
                "verify",
                {
                    "bytes_copied": copied_bytes,
                    "copied_count": copied_count,
                    "staging_path": staging_session_rel,
                    "verified_count": verified_count,
                },
                timestamp=last_verified_timestamp or ref_event.get("timestamp", ""),
            ))

    def maybe_emit_commit_started(ref_event: Dict[str, Any]) -> None:
        nonlocal emitted_commit_started
        if should_emit_commit_started and not emitted_commit_started:
            maybe_emit_verify_completed(ref_event)
            emitted_commit_started = True
            output.append(make_event(
                ref_event,
                "COMMIT_STARTED",
                "commit",
                {
                    "file_count": commit_started_count,
                    "staging_path": staging_session_rel,
                },
                timestamp=first_commit_started_timestamp or ref_event.get("timestamp", ""),
            ))

    for idx, event in enumerate(events):
        et = event.get("event_type")
        phase = str(event.get("phase", ""))
        data = event.get("data", {})
        if not isinstance(data, dict):
            data = {}

        if idx == last_verified_index and should_emit_verify_completed and not emitted_verify_completed:
            maybe_emit_verify_completed(event)
            continue

        if idx == first_commit_started_index and should_emit_commit_started and not emitted_commit_started:
            maybe_emit_commit_started(event)
            continue

        if et in REMOVED_EVENT_TYPES:
            continue

        if et in ("SESSION_STARTED", "SCAN_SUMMARY", "CAMERA_LABEL_DETECTED", "VIDEO_METADATA_FALLBACK_USED", "RECEIPT_PDF_WRITTEN"):
            output.append(make_event(event, et, phase, dict(data)))
            continue

        if et == "SCAN_WARNING":
            new_data = dict(data)
            if "path" in new_data:
                new_data["path"] = rel_to_root(new_data["path"], source_root)
            output.append(make_event(event, et, phase, new_data))
            continue

        if et == "LIBRARY_FILE_HASH_CHANGED":
            output.append(make_event(event, et, phase, _transform_warning_entry(data, source_root, dest_root)))
            continue

        if et == "PLAN_COMPUTED":
            new_data = dict(data)
            new_data.pop("files", None)
            dirs = new_data.get("directories_to_create")
            if isinstance(dirs, list):
                new_data["directories_to_create"] = [rel_to_root(d, dest_root) for d in dirs]
            output.append(make_event(event, et, phase, new_data))
            continue

        if et == "CONFLICT_RENAMED":
            if phase == "plan" and not dry_run:
                continue
            new_data: Dict[str, Any] = {
                "collision_suffix": data.get("collision_suffix", 0),
                "final_path": rel_to_root(data.get("final_path"), dest_root),
                "path": rel_to_root(data.get("path"), source_root),
            }
            output.append(make_event(event, et, phase, new_data))
            continue

        if et == "DUPLICATE_SKIPPED":
            raw_target = data.get("duplicate_of_path") or data.get("final_path")
            new_data = {
                "duplicate_of_path": rel_to_root(raw_target, dest_root),
                "path": rel_to_root(data.get("path"), source_root),
            }
            hash_val = data.get("hash_sha256") or data.get("hash_sha256_source")
            if isinstance(hash_val, str) and hash_val:
                new_data["hash_sha256"] = hash_val
            if data.get("collision_suffix") is not None:
                new_data["collision_suffix"] = data["collision_suffix"]
            output.append(make_event(event, et, phase, new_data))
            continue

        if et == "FILE_COMMITTED":
            if dry_run or phase != "commit":
                continue
            if data.get("executed") is False:
                continue
            is_committed = data.get("outcome") == "committed" or data.get("status") == "committed"
            if not is_committed:
                continue

            maybe_emit_commit_started(event)
            new_data = {
                "final_path": rel_to_root(data.get("final_path"), dest_root),
                "path": rel_to_root(data.get("path"), source_root),
                "verified": True,
            }
            if data.get("bytes") is not None:
                new_data["bytes"] = data["bytes"]
            hash_val = data.get("hash_sha256") or data.get("hash_sha256_source")
            if isinstance(hash_val, str) and hash_val:
                new_data["hash_sha256"] = hash_val
            if data.get("collision_suffix") is not None:
                new_data["collision_suffix"] = data["collision_suffix"]
            move_strategy = data.get("move_strategy")
            if isinstance(move_strategy, str) and move_strategy and move_strategy != "rename":
                new_data["move_strategy"] = move_strategy
            output.append(make_event(event, et, "commit", new_data))
            continue

        if et == "ERROR":
            new_data = dict(data)
            new_data.pop("source_path", None)
            new_data.pop("planned_final_path", None)
            if "path" in new_data:
                new_data["path"] = rel_to_root(new_data["path"], source_root)
            for key in ("staging_path", "final_path", "attempted_final_path"):
                if key in new_data:
                    new_data[key] = rel_to_root(new_data[key], dest_root)
            if phase == "verify":
                failed_verify = failed_verify_by_path.get(new_data.get("path", ""))
                if failed_verify:
                    if "hash_sha256_source" not in new_data and "hash_sha256_source" in failed_verify:
                        new_data["hash_sha256_source"] = failed_verify["hash_sha256_source"]
                    if "hash_sha256_staging" not in new_data and "hash_sha256_staging" in failed_verify:
                        new_data["hash_sha256_staging"] = failed_verify["hash_sha256_staging"]
                    if "hash_match" not in new_data and "hash_match" in failed_verify:
                        new_data["hash_match"] = failed_verify["hash_match"]
                if "hash_match" not in new_data and "hash_sha256_staging" in new_data:
                    new_data["hash_match"] = new_data.get("hash_sha256_source") == new_data.get("hash_sha256_staging")
            elif phase == "commit":
                moved = new_data.pop("moved_before_failure", None)
                remaining = new_data.pop("remaining_after_failure", None)
                if isinstance(moved, list) and "committed_before_failure_count" not in new_data:
                    new_data["committed_before_failure_count"] = len(moved)
                if isinstance(remaining, list) and "remaining_after_failure_count" not in new_data:
                    new_data["remaining_after_failure_count"] = len(remaining)
            output.append(make_event(event, et, phase, new_data))
            continue

        if et == "SUMMARY":
            new_data = dict(data)
            new_data.pop("per_file_outcomes", None)
            new_data.pop("analysis", None)
            new_data.pop("resume_hook", None)

            touched = new_data.get("touched_paths")
            if isinstance(touched, dict):
                raw_created = touched.get("created_directories", [])
                raw_deleted = touched.get("deleted_paths", [])
                raw_receipts = touched.get("written_receipt_files", [])
                new_data["touched_paths"] = {
                    "created_directories": [] if dry_run else [rel_to_root(p, dest_root) for p in raw_created],
                    "deleted_paths": [rel_to_root(p, dest_root) for p in raw_deleted],
                    "written_receipt_files": list(raw_receipts),
                }

            warnings = new_data.get("library_file_hash_changed")
            if isinstance(warnings, list):
                new_data["library_file_hash_changed"] = [
                    _transform_warning_entry(entry, source_root, dest_root)
                    if isinstance(entry, dict)
                    else entry
                    for entry in warnings
                ]

            output.append(make_event(event, et, phase, new_data))
            continue

        if et == "SESSION_FINISHED":
            new_data = dict(data)
            new_data.pop("resume_hook", None)
            output.append(make_event(event, et, phase, new_data))
            continue

        # Unknown future/extension event types pass through unchanged.
        output.append(make_event(event, et, phase, dict(data)))

    for i, event in enumerate(output, start=1):
        event["event_index"] = i
    return output


def serialize_events(events: Sequence[Dict[str, Any]]) -> bytes:
    lines = [
        json.dumps(event, separators=(",", ":"), sort_keys=True, ensure_ascii=False)
        for event in events
    ]
    return ("\n".join(lines) + "\n").encode("utf-8")


def migrate_file(
    receipt_path: Path,
    *,
    dry_run: bool,
    backup_dir: Optional[Path],
    force: bool,
) -> FileMigrationResult:
    try:
        orig_stat = receipt_path.stat()
        raw_bytes = receipt_path.read_bytes()
        raw_text = raw_bytes.decode("utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        return FileMigrationResult(path=receipt_path, status="error", message=f"read failed: {exc}")

    events, _had_truncated_tail, error = parse_ndjson_lines(raw_text)
    if error is not None or events is None:
        return FileMigrationResult(path=receipt_path, status="error", message=error or "unreadable receipt")

    before_lines = len([line for line in raw_text.splitlines() if line.strip()])
    before_bytes = len(raw_bytes)

    if not force and is_already_lean(events):
        return FileMigrationResult(
            path=receipt_path,
            status="skipped_lean",
            before_bytes=before_bytes,
            after_bytes=before_bytes,
            before_lines=before_lines,
            after_lines=len(events),
            message="already lean",
        )

    converted = convert_events(events)
    after_bytes_data = serialize_events(converted)
    after_bytes = len(after_bytes_data)
    after_lines = len(converted)

    if dry_run:
        return FileMigrationResult(
            path=receipt_path,
            status="would_migrate",
            before_bytes=before_bytes,
            after_bytes=after_bytes,
            before_lines=before_lines,
            after_lines=after_lines,
        )

    target_backup_dir = backup_dir if backup_dir is not None else (receipt_path.parent / DEFAULT_BACKUP_DIR_NAME)
    backup_path = target_backup_dir / receipt_path.name
    if backup_path.exists():
        return FileMigrationResult(
            path=receipt_path,
            status="error",
            message=f"backup already exists (refusing to overwrite): {backup_path}",
        )

    tmp_path: Optional[Path] = None
    try:
        target_backup_dir.mkdir(parents=True, exist_ok=True)
        shutil.copy2(receipt_path, backup_path)

        fd, raw_tmp = tempfile.mkstemp(
            prefix=f".{receipt_path.stem}.",
            suffix=".tmp",
            dir=str(receipt_path.parent),
        )
        tmp_path = Path(raw_tmp)
        try:
            with os.fdopen(fd, "wb") as handle:
                handle.write(after_bytes_data)
                handle.flush()
                os.fsync(handle.fileno())
        except Exception:
            raise

        os.utime(tmp_path, ns=(orig_stat.st_atime_ns, orig_stat.st_mtime_ns))
        os.replace(tmp_path, receipt_path)
        tmp_path = None
    except OSError as exc:
        if tmp_path is not None:
            try:
                tmp_path.unlink()
            except OSError:
                pass
        return FileMigrationResult(path=receipt_path, status="error", message=f"write failed: {exc}")

    return FileMigrationResult(
        path=receipt_path,
        status="migrated",
        before_bytes=before_bytes,
        after_bytes=after_bytes,
        before_lines=before_lines,
        after_lines=after_lines,
        message=f"backup: {backup_path}",
    )


def format_bytes(count: int) -> str:
    value = float(count)
    for unit in ("B", "KB", "MB", "GB"):
        if value < 1024 or unit == "GB":
            return f"{value:.1f} {unit}" if unit != "B" else f"{int(value)} {unit}"
        value /= 1024
    return f"{value:.1f} GB"


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="Convert pre-ST-29 Fyluro NDJSON receipts to the lean ST-29 format with backups."
    )
    parser.add_argument(
        "paths",
        nargs="+",
        help="One or more paths: a .ndjson receipt file, a _ingest_receipts directory, "
        "or an archive root directory to search recursively for _ingest_receipts folders.",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Report byte and line savings without modifying files or creating backups.",
    )
    parser.add_argument(
        "--backup-dir",
        type=Path,
        default=None,
        help=f"Optional directory to store original receipt backups (default: <receipt_dir>/{DEFAULT_BACKUP_DIR_NAME}).",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Re-convert receipts even if they already look lean.",
    )
    args = parser.parse_args(argv)

    receipt_files = find_receipt_files(args.paths)
    if not receipt_files:
        print("No .ndjson receipts found under the given path(s).", file=sys.stderr)
        return 1

    backup_dir = args.backup_dir.expanduser().resolve() if args.backup_dir else None
    results = [
        migrate_file(path, dry_run=args.dry_run, backup_dir=backup_dir, force=args.force)
        for path in receipt_files
    ]

    total_before = 0
    total_after = 0
    migrated_count = 0
    skipped_count = 0
    error_count = 0

    for res in results:
        if res.status == "error":
            error_count += 1
            print(f"[error]   {res.path}: {res.message}", file=sys.stderr)
        elif res.status == "skipped_lean":
            skipped_count += 1
            print(f"[skip]    {res.path}: {res.message}")
        else:
            migrated_count += 1
            total_before += res.before_bytes
            total_after += res.after_bytes
            pct = (1.0 - (res.after_bytes / res.before_bytes)) * 100.0 if res.before_bytes > 0 else 0.0
            tag = "[dry-run]" if res.status == "would_migrate" else "[ok]     "
            print(
                f"{tag} {res.path}: {res.before_lines} -> {res.after_lines} lines, "
                f"{format_bytes(res.before_bytes)} -> {format_bytes(res.after_bytes)} ({pct:.1f}% smaller)"
            )

    if migrated_count > 0 and total_before > 0:
        total_pct = (1.0 - (total_after / total_before)) * 100.0
        verb = "Would migrate" if args.dry_run else "Migrated"
        print(
            f"\n{verb} {migrated_count} file(s) "
            f"(skipped {skipped_count}, errors {error_count}): "
            f"{format_bytes(total_before)} -> {format_bytes(total_after)} ({total_pct:.1f}% smaller)"
        )
    else:
        print(f"\nMigrated 0 file(s) (skipped {skipped_count}, errors {error_count}).")

    return 1 if error_count > 0 else 0


if __name__ == "__main__":
    sys.exit(main())
