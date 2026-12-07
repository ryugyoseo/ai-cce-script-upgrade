#!/usr/bin/env python3
"""Validate the Docker AI response and render its internal and user-facing views."""

import argparse
import hashlib
import html
import json
from pathlib import Path
import re
import shutil
from urllib.parse import quote


ACTIONS = {"CHANGE": "변경 후보", "NO_CHANGE": "변경 불필요", "DEFERRED": "보류"}
FIELDS = {"code", "action", "evidence", "before", "after", "reason", "confirm", "function"}
CANDIDATE_FILES = {
    "original": Path("참조/AI/원본제안-AI(생성-판정-수정-제안).md"),
    "response": Path("참조/AI/AI-원본응답.txt"),
    "patch": Path("참조/적용/승인-패치.diff"),
}
APPROVAL = Path("참조/적용/승인대기.json")


def cell(value):
    text = html.escape(" ".join(value.split()), quote=False)
    return text.replace("\\", "&#92;").replace("|", "&#124;").replace("`", "&#96;").replace("[", "&#91;")


def load_response(path, codes):
    result = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(result, dict) or result.keys() != {"items", "unassigned"}:
        raise ValueError("AI 응답에는 items와 unassigned가 필요합니다.")
    if not isinstance(result["unassigned"], list) or not all(isinstance(q, str) for q in result["unassigned"]):
        raise ValueError("항목 미확정 요청은 문자열 목록이어야 합니다.")
    if not isinstance(result["items"], list):
        raise ValueError("items는 목록이어야 합니다.")

    by_code = {}
    for item in result["items"]:
        if not isinstance(item, dict) or item.keys() != FIELDS or not all(isinstance(v, str) for v in item.values()):
            raise ValueError("항목별 필드 또는 자료형이 올바르지 않습니다.")
        code, action = item["code"], item["action"]
        if code not in codes or code in by_code or action not in ACTIONS or not item["reason"].strip():
            raise ValueError(f"선택 범위, 중복, 처리 상태 또는 사유 오류: {code}")
        if (action == "CHANGE") != bool(item["function"].strip()):
            raise ValueError(f"변경 후보에만 교체 함수가 필요합니다: {code}")
        if action == "DEFERRED" and not item["confirm"].strip():
            raise ValueError(f"보류 시 확인할 사항이 필요합니다: {code}")
        if action == "CHANGE" and item["confirm"].strip():
            item = {**item, "action": "DEFERRED", "function": ""}
        by_code[code] = item
    if set(by_code) != set(codes):
        raise ValueError("선택 항목 누락: " + ", ".join(code for code in codes if code not in by_code))
    return [by_code[code] for code in codes], result["unassigned"]


def fence(text, language):
    length = max((len(run) for run in re.findall(r"`+", text)), default=2) + 1
    marker = "`" * max(3, length)
    return f"{marker}{language}\n{text.rstrip()}\n{marker}"


def table(items, applied=False):
    rows = [
        "## 판정 변경표", "",
        "| 항목 | 확인 증거 | 수정 전 | 수정 후 제안 | 변경 이유 | 상태 | 확인 필요 |",
        "|---|---|---|---|---|---|---|",
    ]
    for item in items:
        state = "적용 완료" if applied and item["action"] == "CHANGE" else ACTIONS[item["action"]]
        fields = [item["code"], item["evidence"], item["before"], item["after"], item["reason"], state,
                  item["confirm"] or "—"]
        rows.append("| " + " | ".join(cell(v.strip() or "—") for v in fields) + " |")
    return rows


def render_ai(args):
    items, unassigned = load_response(args.response, args.codes.split(","))
    document = table(items)
    if any(q.strip() for q in unassigned):
        document.extend(["", "## 항목 매핑 확인 필요", ""])
        document.extend(f"- {cell(q)}" for q in unassigned if q.strip())
    document += ["", "<!-- AUTOMATION_PLAN_BEGIN -->"]
    document.extend(f"{i['code']} | {i['action']} | {' '.join(i['reason'].split())}" for i in items)
    document += ["<!-- AUTOMATION_PLAN_END -->"]
    for item in items:
        if item["action"] == "CHANGE":
            code = item["code"]
            block = "\n".join([f"<!-- AUTOMATION_REPLACE_BEGIN {code} -->", item["function"].rstrip("\r\n"),
                               f"<!-- AUTOMATION_REPLACE_END {code} -->"])
            document += ["", fence(block, "bash")]
    args.output.write_text("\n".join(document) + "\n", encoding="utf-8")


def user_notes(text):
    marker = "\n## 사용자 보완 요청\n"
    if marker not in text:
        return ""
    notes = text.rsplit(marker, 1)[1]
    return re.sub(r"(?m)^<!-- 다음 사이클에 .* -->\n?", "", notes).strip()


def request_text(path, codes):
    text = path.read_text(encoding="utf-8-sig")
    if "\n# 고도화 제안서\n" not in text:
        return text
    body, _, _ = text.rpartition("\n## 사용자 보완 요청\n")
    if not body:
        body = text
    sections = re.split(r"^## (.+)$", body, flags=re.M)
    request = []
    for title, body in zip(sections[1::2], sections[2::2]):
        if title == "판정 변경표":
            rows = [row for row in body.splitlines() if re.match(r"^\|\s*(UCDOK[0-9]{2})\s*\|", row)]
            if rows:
                body = "\n".join(line for line in body.splitlines()
                                 if line.startswith("|") and (line not in rows or line.split("|")[1].strip() in codes))
        elif title != "항목 매핑 확인 필요":
            continue
        if body.strip():
            request.extend([f"## {title}", body.strip()])
    notes = user_notes(text)
    if notes:
        request.extend(["## 사용자 보완 요청", notes])
    return "\n\n".join(request)


def link(file, root, label):
    return f"[{label}](./{quote(str(file.relative_to(root)), safe='/')})"


def render_public(args):
    root = args.output.parent
    document = [f"**{args.state}**", "", "# 고도화 제안서", "",
                f"- 실행 모드 `{args.mode}` · 검토 범위 `{args.codes or '미확정'}`"]
    for label, value in (("상태", args.cycle_status), ("제안 처리 상태", args.scope), ("소요 시간", args.elapsed)):
        if value:
            document.append(f"- {label}: {cell(value)}")
    if args.error:
        document.append(f"- 중단 사유 {cell(args.error)}")
    if args.reused:
        document.append(f"- SHA가 일치한 이전 검토 재사용 `{args.reused}`")
    for path, label in ((args.result, "진단 XML"), (args.script, "실행 스크립트"),
                        (args.patch, "검증된 변경 패치")):
        if path is not None and path.is_file() and (path != args.patch or path.stat().st_size):
            document.append("- " + link(path, root, label))
    if args.input is not None and args.input.is_file():
        request = args.input.read_text(encoding="utf-8-sig")
        if "\n# 고도화 제안서\n" in request:
            request = request_text(args.input, args.codes.split(","))
        document += ["", "## 사용자 요청 원문", "", fence(request.strip() or "(입력 없음)", "text")]
        document.append("- " + link(args.input, root, "제출한 전체 파일"))
    if args.original.is_file() and args.original.stat().st_size:
        if args.response.is_file():
            try:
                items, questions = load_response(args.response, args.codes.split(","))
            except (OSError, ValueError):
                items = None
        else:
            items = None
        if items is not None:
            document += [""] + table(items, args.applied)
            if any(q.strip() for q in questions):
                document += ["", "## 항목 매핑 확인 필요", ""]
                document.extend("- " + cell(q) for q in questions if q.strip())
        else:
            raw = args.original.read_text(encoding="utf-8").split("<!-- AUTOMATION_", 1)[0]
            document += ["", raw.strip()]
        document += ["", "- " + link(args.original, root, "AI 검토 원본")]
    document += ["", "## 사용자 보완 요청", "",
                 "<!-- 다음 사이클에 요청할 내용을 이 아래에 자유롭게 작성합니다. -->", ""]
    args.output.write_text("\n".join(document), encoding="utf-8")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def save_candidate(args):
    directory = args.proposal.parent
    files = {"proposal": digest(args.proposal)}
    files.update({name: digest(directory / path) for name, path in CANDIDATE_FILES.items()})
    candidate = {"files": files, "base": args.base, "codes": args.codes, "scope": args.scope}
    (directory / APPROVAL).write_text(json.dumps(candidate) + "\n", encoding="utf-8")


def copy_candidate(args):
    directory = args.proposal.parent
    receipt = directory / APPROVAL
    if not receipt.is_file():
        return False
    try:
        record = json.loads(receipt.read_text(encoding="utf-8"))
        if record["files"]["proposal"] != digest(args.proposal):
            return False
        if (record["base"], record["codes"], record["scope"]) != (args.base, args.codes, args.scope):
            raise ValueError("승인 후보의 원본 또는 실행 범위가 달라졌습니다. 적용 전에 다시 검토하십시오.")
        if any(record["files"][name] != digest(directory / path) for name, path in CANDIDATE_FILES.items()):
            raise ValueError("승인 후보 파일이 달라졌습니다. 적용 전에 다시 검토하십시오.")
    except (OSError, TypeError, KeyError) as error:
        raise ValueError("승인 후보 기록을 확인할 수 없습니다. 적용 전에 다시 검토하십시오.") from error
    for path in CANDIDATE_FILES.values():
        shutil.copyfile(directory / path, args.directory / path)
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    internal = commands.add_parser("ai")
    internal.add_argument("response", type=Path)
    internal.add_argument("codes")
    internal.add_argument("output", type=Path)
    request = commands.add_parser("request")
    request.add_argument("input", type=Path)
    request.add_argument("codes")
    public = commands.add_parser("public")
    for field in ("output", "response", "original", "input", "patch", "script", "result"):
        public.add_argument(f"--{field}", type=Path, required=field in {"output", "response", "original"})
    for field in ("state", "mode", "codes", "error", "reused", "cycle-status", "scope", "elapsed"):
        public.add_argument(f"--{field}", default="")
    public.add_argument("--applied", action="store_true")
    for name in ("save", "reuse"):
        candidate = commands.add_parser(name)
        candidate.add_argument("proposal", type=Path)
        candidate.add_argument("base")
        candidate.add_argument("codes")
        candidate.add_argument("scope")
        if name == "reuse":
            candidate.add_argument("directory", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "request":
            print(request_text(args.input, args.codes.split(",")))
        elif args.command == "save":
            save_candidate(args)
        elif args.command == "reuse":
            if not copy_candidate(args):
                parser.exit(2)
        else:
            (render_ai if args.command == "ai" else render_public)(args)
    except (OSError, ValueError) as error:
        parser.exit(1, f"제안서 처리 실패: {error}\n")


if __name__ == "__main__":
    main()
