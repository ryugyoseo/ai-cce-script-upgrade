#!/usr/bin/env python3
"""Record workspace saves locally and render an on-demand KST work report."""

import argparse
import difflib
import fcntl
import json
import os
import re
import subprocess
import time
from datetime import date, datetime, timedelta, timezone
from pathlib import Path


KST = timezone(timedelta(hours=9))
SUMMARY = Path("docs/daily_work_summary")
EXCLUDED = {
    ".git", ".aws", ".codex", ".agents", ".ssh", ".venv", "node_modules",
    "__pycache__", "backup", "reports", "old_reports", "old", "vendor", "dist", "build",
}
TEXT_SUFFIXES = {".py", ".sh", ".md", ".html", ".json", ".jsonc", ".yml", ".yaml",
                 ".toml", ".csv", ".tsv", ".txt", ".js", ".ts", ".css", ".sql"}
SECRET_FILE = re.compile(r"(?i)(?:^\.|credentials?|secrets?|\.bak$|_bak$|\.tfstate)")
SECRET_LINE = re.compile(
    r"(?i)(?:\b(?:[a-z0-9_-]+[_-])?(?:password|passwd|pwd|passphrase|authorization|api[-_ ]?key|"
    r"access[-_ ]?key|client[-_ ]?secret|private[-_ ]?key|(?:auth|access|refresh)[-_ ]?token|"
    r"token|secret|credentials?)[\"']?\s*[:=]|\b(?:bearer|basic)\s+[a-z0-9])"
)
SECRET_VALUE = re.compile(
    r"(?:\b(?:sk-[A-Za-z0-9_-]{10,}|gh[pousr]_[A-Za-z0-9_]{12,}|AKIA[A-Z0-9]{16}|"
    r"eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)|"
    r"[a-zA-Z][a-zA-Z0-9+.-]*://[^\s/@:]+:[^\s/@]+@)"
)
OPAQUE_VALUE = re.compile(r"[A-Za-z0-9/+_=-]{24,}")
CODEX_TOKEN_FIELDS = ("input_tokens", "cached_input_tokens", "output_tokens", "total_tokens")


def visible(path):
    return (
        path != SUMMARY and SUMMARY not in path.parents
        and not any(part in EXCLUDED or part.startswith(".env") for part in path.parts)
        and not SECRET_FILE.search(path.name)
        and (path.suffix.lower() in TEXT_SUFFIXES or path.name in {"Dockerfile", "Makefile"})
    )


def redact(text):
    text = re.sub(r"-----BEGIN [^\n]+-----[\s\S]*?(?:-----END [^\n]+-----|$)", "[MASKED BLOCK]", text)
    safe = []
    secret_indent = None
    for line in text.splitlines():
        indent = len(line) - len(line.lstrip())
        if secret_indent is not None:
            if not line.strip() or indent > secret_indent:
                safe.append("[MASKED CREDENTIAL LINE]")
                continue
            secret_indent = None
        if SECRET_LINE.search(line):
            safe.append("[MASKED CREDENTIAL LINE]")
            if re.search(r":\s*(?:[|>][-+]?)?$", line):
                secret_indent = indent
        else:
            safe.append(OPAQUE_VALUE.sub("[MASKED VALUE]", SECRET_VALUE.sub("[MASKED VALUE]", line)))
    return safe


def read_workspace(root, previous):
    current = {}
    for directory, dirs, files in os.walk(root):
        folder = Path(directory)
        dirs[:] = [name for name in dirs if name not in EXCLUDED and not name.startswith(".env")
                   and not (folder / name).is_symlink()
                   and (folder / name).relative_to(root) != SUMMARY]
        for name in files:
            path = folder / name
            rel = path.relative_to(root)
            if not visible(rel) or path.is_symlink():
                continue
            try:
                stat = path.stat()
                if not path.is_file() or stat.st_size > 512_000:
                    continue
                stamp = (stat.st_mtime_ns, stat.st_size)
                old = previous.get(rel)
                current[rel] = old if old and old[0] == stamp else (stamp, path.read_text(encoding="utf-8"))
            except (OSError, UnicodeError):
                continue
    return current


def change_event(path, before, after):
    before_lines, after_lines = before.splitlines(), after.splitlines()
    matcher = difflib.SequenceMatcher(None, before_lines, after_lines)
    changed = [op for op in matcher.get_opcodes() if op[0] != "equal"]
    added = sum(j2 - j1 for _, _, _, j1, j2 in changed)
    removed = sum(i2 - i1 for _, i1, i2, _, _ in changed)
    edited_chars = sum(
        sum(len(line) + 1 for line in before_lines[i1:i2] + after_lines[j1:j2])
        for _, i1, i2, j1, j2 in changed
    )
    # Mask the full text first when extracting excerpts, including multiline keys.
    # A multiline block may change line positions, so suppress excerpts in that case.
    safe_before, safe_after = redact(before), redact(after)
    excerpts = []
    if (len(safe_before), len(safe_after)) == (len(before_lines), len(after_lines)):
        for _, i1, i2, j1, j2 in changed:
            excerpts.extend("- " + line.strip()[:160] for line in safe_before[i1:i2] if line.strip())
            excerpts.extend("+ " + line.strip()[:160] for line in safe_after[j1:j2] if line.strip())
            if len(excerpts) >= 6:
                break
    return {
        "timestamp": datetime.now(KST).isoformat(timespec="seconds"),
        "path": str(path),
        "action": "수정",
        "estimated_tokens": (edited_chars + 3) // 4,
        "added_lines": added,
        "removed_lines": removed,
        "changes": excerpts[:6],
    }


def local_output(root):
    for path in (root / "docs", root / SUMMARY, root / SUMMARY / ".raw_logs"):
        if path.is_symlink():
            raise SystemExit(f"심볼릭 링크인 출력 경로에는 기록할 수 없습니다: {path}")
    return root / SUMMARY


def watch(root, interval):
    log_dir = local_output(root) / ".raw_logs"
    log_dir.mkdir(parents=True, exist_ok=True)
    flags = os.O_WRONLY | os.O_CREAT | os.O_APPEND | os.O_NOFOLLOW
    with os.fdopen(os.open(log_dir / ".watch.lock", flags, 0o600), "a", encoding="utf-8") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        previous = read_workspace(root, {})
        print("work tracker ready", flush=True)
        while True:
            time.sleep(interval)
            current = read_workspace(root, previous)
            for path, (_, after) in sorted(current.items()):
                existed = path in previous
                before = previous[path][1] if existed else ""
                if existed and before == after:
                    continue
                event = change_event(path, before, after)
                if not existed:
                    event["action"] = "생성"
                log = log_dir / (event["timestamp"][:10] + ".jsonl")
                with os.fdopen(os.open(log, flags, 0o600), "a", encoding="utf-8") as handle:
                    handle.write(json.dumps(event, ensure_ascii=False) + "\n")
            previous = current


def git_summary(root):
    try:
        scan = subprocess.run(["git", "status", "--porcelain=v1", "-z", "--untracked-files=all"],
                              cwd=root, capture_output=True, text=True, check=False)
    except FileNotFoundError:
        return ["Git 명령을 사용할 수 없습니다."]
    if scan.returncode:
        return ["Git 작업 트리를 확인할 수 없습니다."]
    values = iter(scan.stdout.split("\0"))
    found = []
    for entry in values:
        if len(entry) < 4:
            continue
        status, name = entry[:2], entry[3:]
        if "R" in status or "C" in status:
            next(values, "")
        if visible(Path(name)):
            found.append(f"- `{name.replace(chr(10), ' ')}` · `{status.strip()}`")
    return found or ["현재 추적 범위에 Git 변경이 없습니다."]


def report_value(text, label):
    match = re.search(rf"(?m)^- {re.escape(label)}:\s*(.+)$", text)
    return match.group(1).strip() if match else "확인 불가"


def cycle_log_tokens(cycle):
    values = []
    for log in cycle.rglob("AI-실행.log"):
        try:
            text = log.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        values.extend(int(value.replace(",", "")) for value in
                      re.findall(r"(?m)^tokens used\s*\n([0-9,]+)\s*$", text))
    return sum(values) if values else None


def automation_events(root, day):
    found = []
    prefix = "automation_" + day.replace("-", "") + "_"
    for base in (root / "reports", root / "old_reports"):
        if not base.is_dir():
            continue
        for cycle in base.glob(prefix + "*"):
            if not cycle.is_dir():
                continue
            proposal = cycle / "고도화 제안서.md"
            text = proposal.read_text(encoding="utf-8", errors="replace") if proposal.is_file() else ""
            stamp = cycle.name.rsplit("_", 1)[-1]
            clock = f"{stamp[:2]}:{stamp[2:4]}:{stamp[4:6]}" if len(stamp) == 6 else "시간 미확정"
            state = report_value(text, "상태").strip("*")
            if state == "확인 불가" and text.startswith("**"):
                state = text.splitlines()[0].strip("*")
            found.append({
                "id": cycle.name,
                "time": clock,
                "state": state,
                "scope": report_value(text, "제안 처리 상태"),
                "elapsed": report_value(text, "소요 시간"),
                "tokens": cycle_log_tokens(cycle),
                "path": str(cycle.relative_to(root)),
            })
    return sorted(found, key=lambda item: item["id"])


def codex_token_snapshot(usage):
    if not isinstance(usage, dict):
        return None
    values = tuple(usage.get(field) for field in CODEX_TOKEN_FIELDS)
    if any(type(value) is not int or value < 0 for value in values):
        return None
    if values[1] > values[0]:
        return None
    return values


def codex_session_usage(path, root, day):
    previous = None
    cwd = None
    totals = [0] * len(CODEX_TOKEN_FIELDS)
    found = False
    with path.open(encoding="utf-8", errors="replace") as session:
        for line in session:
            if not any(f'"{kind}"' in line for kind in ("session_meta", "turn_context", "token_count")):
                continue
            try:
                record = json.loads(line)
            except json.JSONDecodeError:
                continue
            if not isinstance(record, dict):
                continue
            record_type = record.get("type")
            payload = record.get("payload") or {}
            if not isinstance(payload, dict):
                continue
            if record_type == "session_meta":
                if payload.get("originator") != "vscode_agent_host" and payload.get("source") != "vscode":
                    return None
                cwd = payload.get("cwd")
                if cwd != str(root):
                    return None
            elif record_type == "turn_context":
                cwd = payload.get("cwd", cwd)
            elif record_type == "event_msg" and payload.get("type") == "token_count":
                info = payload.get("info")
                if not isinstance(info, dict):
                    continue
                current = codex_token_snapshot(info.get("total_token_usage"))
                if current is None:
                    continue
                last = codex_token_snapshot(info.get("last_token_usage"))
                # Use cumulative deltas to avoid counting repeated usage events.
                if previous is not None and current[-1] == previous[-1]:
                    previous = current
                    continue
                if previous is not None and all(new >= old for new, old in zip(current, previous)):
                    delta = tuple(new - old for new, old in zip(current, previous))
                    if delta[1] > delta[0]:
                        delta = last
                else:
                    delta = last
                previous = current
                if cwd != str(root) or delta is None or not delta[-1]:
                    continue
                try:
                    stamp = datetime.fromisoformat(record["timestamp"])
                except (KeyError, ValueError, TypeError):
                    continue
                if stamp.tzinfo is not None and stamp.astimezone(KST).date().isoformat() == day:
                    totals = [sum(pair) for pair in zip(totals, delta)]
                    found = True
    return totals if found else None


def codex_usage(root, day, codex_home):
    totals = [0] * len(CODEX_TOKEN_FIELDS)
    sessions = set()
    for directory in (codex_home / "sessions", codex_home / "archived_sessions"):
        for path in directory.rglob("rollout-*.jsonl"):
            if path.is_symlink() or path.name in sessions:
                continue
            try:
                usage = codex_session_usage(path, root, day)
            except OSError:
                continue
            if usage is not None:
                sessions.add(path.name)
                totals = [sum(pair) for pair in zip(totals, usage)]
    return len(sessions), dict(zip(CODEX_TOKEN_FIELDS, totals))


def display_tokens(value):
    return f"{value:,}" if value is not None else "기록 없음"


def modified_file_evidence(root, day, logged_files):
    evidence = []
    for directory, dirs, files in os.walk(root):
        folder = Path(directory)
        dirs[:] = [name for name in dirs if name not in EXCLUDED and not name.startswith(".env")
                   and not (folder / name).is_symlink()
                   and (folder / name).relative_to(root) != SUMMARY]
        for name in files:
            path = folder / name
            rel = path.relative_to(root)
            if not visible(rel) or str(rel) in logged_files or path.is_symlink():
                continue
            try:
                stamp = datetime.fromtimestamp(path.stat().st_mtime, KST)
            except OSError:
                continue
            if stamp.date().isoformat() == day:
                evidence.append((stamp, str(rel)))
    return sorted(evidence)


def make_report(root, day, codex_home):
    output_dir = local_output(root)
    output_dir.mkdir(parents=True, exist_ok=True)
    (output_dir / ".raw_logs").mkdir(parents=True, exist_ok=True)
    log = output_dir / ".raw_logs" / f"{day}.jsonl"
    events = []
    if log.is_file() and not log.is_symlink():
        for line in log.read_text(encoding="utf-8").splitlines():
            try:
                events.append(json.loads(line))
            except json.JSONDecodeError:
                continue
    tokens = sum(event["estimated_tokens"] for event in events)
    files = {event["path"] for event in events}
    cycles = automation_events(root, day)
    inferred = modified_file_evidence(root, day, files)
    cycle_usage = [cycle["tokens"] for cycle in cycles if cycle["tokens"] is not None]
    automation_total = sum(cycle_usage) if cycle_usage else None
    session_count, session_usage = codex_usage(root, day, codex_home)
    lines = [f"## 작업 기록 · {day} KST", "", "### 토큰 사용량", "",
             f"- VS Code Codex 세션 실측 토큰 **{display_tokens(session_usage['total_tokens'] if session_count else None)}**"
             f" · 세션 **{session_count}개**"]
    if session_count:
        input_total = session_usage["input_tokens"]
        cached = session_usage["cached_input_tokens"]
        lines.append(f"  - 입력 **{input_total:,}** (캐시 읽기 **{cached:,}**, 캐시 외 **{input_total - cached:,}**) · 출력 **{session_usage['output_tokens']:,}**")
        lines.append(f"  - 집계 시각 {datetime.now(KST):%Y-%m-%d %H:%M:%S} KST. 입력에는 캐시에서 재사용한 문맥도 포함됩니다. 결제·한도 차감량은 별도입니다.")
    lines.extend([f"- 자동화 사이클 **{len(cycles)}회** · AI 로그 토큰 합계 **{display_tokens(automation_total)}**"
                  f" · 사용량 기록 **{len(cycle_usage)}회**",
             f"- 파일 변경 예상 토큰 **{display_tokens(tokens if events else None)}**",
             "- 파일 변경 예상 토큰은 감시기가 저장한 변경 글자 수를 4로 나눈 추정치입니다.",
             "", "### 파일 저장 활동", "",
             f"- 작업 횟수 **{len(events)}회** · 파일 **{len(files)}개**",
             ""])
    for event in events:
        path = Path(event["path"])
        lines.extend([f"### [{event['timestamp'][11:19]} KST] {path.name} {event['action']}", "",
                      f"- 수정 파일 `{path}`",
                      f"- 작업 내용은 {event['added_lines']}줄 추가, {event['removed_lines']}줄 제거입니다.",
                      f"- 파일 변경 예상 토큰 **{display_tokens(event['estimated_tokens'])}**"])
        for excerpt in event["changes"][:2]:
            lines.append(f"  - `{excerpt.replace(chr(96), chr(39))}`")
        lines.append("")
    if not events:
        lines.extend(["이 날짜에 감시기가 기록한 저장 이벤트가 없습니다. 아래 자동화 보고서와 파일 수정시각 증거로 감시 외 활동을 보완합니다.", ""])
    lines.extend(["## 자동화 사이클 활동", ""])
    if cycles:
        for cycle in cycles:
            lines.extend([f"### [{cycle['time']} KST] {cycle['id']}", "",
                          f"- 상태: {cycle['state']}",
                          f"- 처리: {cycle['scope']}",
                          f"- 소요: {cycle['elapsed']}",
                          f"- AI 로그 토큰: **{display_tokens(cycle['tokens'])}**",
                          f"- 근거 폴더: `{cycle['path']}`", ""])
    else:
        lines.extend(["이 날짜에 확인된 자동화 사이클 보고서가 없습니다.", ""])
    lines.extend(["## 감시기 외 파일 변경 증거", ""])
    if inferred:
        lines.append("JSONL 저장 이벤트가 없거나 누락된 경우를 보완하기 위한 파일 수정시각 증거입니다. 변경 내용 자체를 복원한 기록은 아닙니다.")
        lines.append("")
        for stamp, path in inferred[:100]:
            lines.append(f"- `{stamp:%H:%M:%S}` · `{path}`")
        if len(inferred) > 100:
            lines.append(f"- 외 {len(inferred) - 100}개")
        lines.append("")
    else:
        lines.extend(["이 날짜의 추가 파일 수정시각 증거가 없습니다.", ""])
    repeated = len(events) - len(files)
    lines.extend(["## 보고서 생성 시점의 Git 상태", "", *git_summary(root), "",
                  "## AI 활용 및 종합 피드백", "",
                  f"- 같은 파일에 대한 추가 저장이 {repeated}회 기록됐습니다. 반복 수정은 관련 파일·검증 범위를 묶어 점검합니다.",
                  "- 여러 파일에서 같은 변경이 반복되면 공통 함수와 테스트 입력 분리를 검토합니다.",
                  "- 파일 수정시각은 변경 사실의 보조 증거이며 작업 의도와 변경 전후 내용은 JSONL·자동화 제안서·상세 보고서로 확인합니다.", ""])
    begin, end = "<!-- WORK_TRACKER_BEGIN -->", "<!-- WORK_TRACKER_END -->"
    block = begin + "\n" + "\n".join(lines) + end
    report = output_dir / f"{day}.md"
    if report.is_symlink():
        raise SystemExit("심볼릭 링크인 보고서 경로에는 기록할 수 없습니다.")
    before = report.read_text(encoding="utf-8") if report.is_file() else f"# {day} 일일 결과보고서\n"
    pattern = re.compile(re.escape(begin) + r"[\s\S]*?" + re.escape(end))
    if pattern.search(before):
        after = pattern.sub(lambda _: block, before, count=1)
    else:
        after = before.rstrip() + "\n\n" + block + "\n"
    report.write_text(after, encoding="utf-8")
    print(report)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    subcommands = parser.add_subparsers(dest="command", required=True)
    monitor = subcommands.add_parser("watch")
    monitor.add_argument("--interval", type=float, default=2.0)
    report = subcommands.add_parser("report")
    report.add_argument("--date", type=date.fromisoformat, default=datetime.now(KST).date())
    report.add_argument("--codex-home", type=Path, default=Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex"),
                        help="로컬 VS Code Codex 세션 기록 디렉터리")
    args = parser.parse_args()
    if args.command == "watch":
        if args.interval <= 0:
            parser.error("interval must be positive")
        try:
            watch(args.root.resolve(), args.interval)
        except KeyboardInterrupt:
            pass
    else:
        make_report(args.root.resolve(), args.date.isoformat(), args.codex_home.expanduser())


if __name__ == "__main__":
    main()
