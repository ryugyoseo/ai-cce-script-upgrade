"""Append applied Docker item changes by comparing source files with their backups."""

import difflib
import fcntl
import re
import sys
from pathlib import Path


FUNCTION = re.compile(r"(?ms)^([ \t]*)(UCDOK[0-9]{2})\(\) \{\n.*?^\1\}[ \t]*$")
CRITERIA = re.compile(r"UCDOK[0-9]{2}")
HEADER = (
    "# 항목 수정기록\n\n"
    "| 사이클 | 모드 | 버전 | 항목 | 변경 파일 | 변경량 | 사이클 상태 |\n"
    "| --- | --- | --- | --- | --- | --- | --- |\n"
)


def sections(path, text):
    if path == "collectors/docker/docker_items.sh":
        functions = {match[2]: match[0] for match in FUNCTION.finditer(text)}
        return {**functions, "공통": FUNCTION.sub("", text).strip()}
    if path.startswith("references/04.") and path.endswith(".csv"):
        rows, common = {}, []
        for line in text.splitlines():
            cells = line.split("\t")
            if len(cells) > 3 and CRITERIA.fullmatch(cells[3]):
                rows[cells[3]] = line
            else:
                common.append(line)
        return {**rows, "공통": "\n".join(common)}
    return {"공통": text}


def change_size(before, after):
    added = removed = 0
    for tag, i, j, a, b in difflib.SequenceMatcher(
        a=before.splitlines(), b=after.splitlines(), autojunk=False
    ).get_opcodes():
        if tag != "equal":
            removed += j - i
            added += b - a
    return f"+{added} / −{removed}" if added or removed else "개행 변경"


def main():
    root_name, cycle, mode, version, state, *files = sys.argv[1:]
    root = Path(root_name)
    rows = []
    for relative, backup in zip(files[::2], files[1::2], strict=True):
        current = root / relative
        before = sections(relative, Path(backup).read_text(encoding="utf-8") if backup else "")
        after = sections(relative, current.read_text(encoding="utf-8") if current.is_file() else "")
        for item in sorted(before.keys() | after.keys()):
            old, new = before.get(item, ""), after.get(item, "")
            if old != new:
                rows.append((cycle, mode, version, item, relative, change_size(old, new), state))
    if not rows:
        return
    destination = root / "references/05. 항목_수정기록.md"
    with destination.open("a+", encoding="utf-8") as history:
        fcntl.flock(history, fcntl.LOCK_EX)
        history.seek(0)
        previous = history.read()
        if any(line.startswith(f"| {cycle} |") for line in previous.splitlines()):
            return
        if not previous:
            history.write(HEADER)
        elif not previous.endswith("\n"):
            history.write("\n")
        for row in rows:
            cells = [cell.replace("|", "&#124;").replace("\n", " ") for cell in row]
            history.write("| " + " | ".join(cells) + " |\n")


if __name__ == "__main__":
    main()
