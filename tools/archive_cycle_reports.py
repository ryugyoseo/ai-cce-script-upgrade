#!/usr/bin/env python3
"""Keep the newest two automation cycles and archive older report directories."""

import argparse
import json
import re
import shutil
from datetime import datetime, timedelta, timezone
from urllib.parse import unquote
from pathlib import Path

KST = timezone(timedelta(hours=9))


def replace_paths(path, replacements):
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeError):
        return
    updated = text.replace("old_old_reports/", "old_reports/")
    if replacements:
        names = "|".join(map(re.escape, sorted(replacements, key=len, reverse=True)))
        updated = re.sub(r"(?<![\w./-])(?:" + names + r")(?=$|[/\s)\]\"'`])",
                         lambda match: replacements[match[0]], updated)
    if updated != text:
        path.write_text(updated, encoding="utf-8")


def mark_missing_archive_links(path):
    """Keep failed-cycle history readable when an artifact was never created."""
    text = path.read_text(encoding="utf-8")
    pattern = re.compile(r"\[([^]]+)]\((\.\./old_reports/[^)]+)\)")

    def replace(match):
        target = (path.parent / unquote(match.group(2))).resolve()
        return match.group(0) if target.exists() else f"{match.group(1)} (파일 미생성)"

    updated = pattern.sub(replace, text)
    if updated != text:
        path.write_text(updated, encoding="utf-8")


def newest_artifact_time(folder):
    timestamps = [path.lstat().st_mtime_ns for path in folder.rglob("*") if path.is_file() or path.is_symlink()]
    return max(timestamps, default=folder.lstat().st_mtime_ns)


def archive_copy_name(folder, stamp):
    suffix = datetime.fromtimestamp(stamp / 1_000_000_000, KST).strftime("%Y%m%d_%H%M%S")
    preserved = folder.with_name(f"{folder.name}_archived_{suffix}")
    number = 2
    while preserved.exists() or preserved.is_symlink():
        preserved = folder.with_name(f"{folder.name}_archived_{suffix}_{number}")
        number += 1
    return preserved


def record_move(root, source, destination, replacements):
    old = source.relative_to(root).as_posix()
    new = destination.relative_to(root).as_posix()
    replacements.update({str(source): str(destination), f"../{old}": f"../{new}", old: new})


def archive_report(root, source, destination, replacements):
    if not destination.exists() and not destination.is_symlink():
        shutil.move(str(source), str(destination))
        record_move(root, source, destination, replacements)
        return
    source_stamp = newest_artifact_time(source)
    if destination.is_symlink() or not destination.is_dir() or source_stamp <= newest_artifact_time(destination):
        preserved_source = archive_copy_name(destination, source_stamp)
        shutil.move(str(source), str(preserved_source))
        record_move(root, source, preserved_source, replacements)
        return
    preserved_destination = archive_copy_name(destination, newest_artifact_time(destination))
    shutil.move(str(destination), str(preserved_destination))
    try:
        shutil.move(str(source), str(destination))
    except OSError:
        if not destination.exists():
            shutil.move(str(preserved_destination), str(destination))
        raise
    record_move(root, destination, preserved_destination, replacements)
    record_move(root, source, destination, replacements)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--keep", type=int, default=2)
    args = parser.parse_args()
    if args.keep < 1:
        parser.error("--keep must be at least 1")

    root = args.root.resolve()
    reports = root / "reports"
    archive = root / "old_reports"
    archive.mkdir(parents=True, exist_ok=True)
    cycles = sorted((path for path in reports.glob("automation_*") if path.is_dir() and not path.is_symlink()),
                    key=lambda path: path.name, reverse=True)
    targets = cycles[args.keep:]
    targets.extend(path for path in reports.glob("audit_lab_*") if path.is_dir() and not path.is_symlink())
    replacements = {}
    moved = []
    for source in targets:
        destination = archive / source.name
        archive_report(root, source, destination, replacements)
        moved.append(source.name)

    for path in (root / "references/02. 자동화 수행 이력.md",
                 root / "docs/Codex 작업 인수인계.md",
                 reports / ".ai-review-state.json"):
        if path.is_file():
            replace_paths(path, replacements)
    history = root / "references/02. 자동화 수행 이력.md"
    if history.is_file():
        mark_missing_archive_links(history)

    print(f"kept={','.join(path.name for path in cycles[:args.keep]) or 'none'}")
    print(f"moved={','.join(moved) or 'none'}")


if __name__ == "__main__":
    main()
