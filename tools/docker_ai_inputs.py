#!/usr/bin/env python3
"""Assemble selected Docker evidence and track reusable item review states."""

import csv
import hashlib
import io
import json
import re
import sys
import xml.etree.ElementTree as ET
from datetime import datetime
from pathlib import Path


def digest(data):
    return hashlib.sha256(data).hexdigest()


def write_json(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def section(text, headings):
    blocks = re.split(r"(?m)^(## .+)$", text)
    selected = []
    for title, body in zip(blocks[1::2], blocks[2::2]):
        if any(title.startswith(f"## {heading}") for heading in headings):
            selected.extend((title, body.strip()))
    return "\n\n".join(selected)


def read_reference(path):
    data = path.read_bytes()
    try:
        return data.decode("utf-8-sig")
    except UnicodeDecodeError:
        return data.decode("cp949")


def reference_fragment(text, target, code, prcc, guide):
    """Give AI the same reference slice that decides whether to reuse its review."""
    if target.endswith("01. 사전 지시사항.md"):
        return section(text, ("기준과 XML", "5."))
    if target.endswith("신구대조표_docker.csv"):
        rows = list(csv.reader(io.StringIO(text)))
        matched = [row for row in rows if prcc in row[:1] or prcc in row[6:7]]
        if not matched:
            return ""
        output = io.StringIO()
        csv.writer(output, lineterminator="\n").writerows(rows[:4] + matched)
        return output.getvalue()
    if target.endswith("read_ko_v3.txt"):
        if "read_ko_v3" not in guide:
            return ""
        clauses = set()
        for chapter, first, end_chapter, last in re.findall(r"\b([1-7])\.(\d+)(?:~([1-7])\.(\d+))?", guide):
            if chapter == end_chapter:
                clauses.update(f"{chapter}.{n}" for n in range(int(first), int(last) + 1))
            else:
                clauses.add(f"{chapter}.{first}")
        if code == "UCDOK01":
            clauses.difference_update(f"3.{n}" for n in range(7, 15))
        body = re.split(r"(?m)^부록:[ \t]*요약표[ \t]*$", text, maxsplit=1)[0]
        headings = list(re.finditer(r"(?m)^([1-7]\.\d+) [^\t\n]+\((?:수동|자동)\) *$", body))
        limits = [heading.start() for heading in headings[1:]] + [len(body)]
        return "\n\n".join(
            body[heading.start():limit].strip()
            for heading, limit in zip(headings, limits) if heading[1] in clauses
        )
    return text


def load_state(root):
    try:
        state = json.loads((root / "reports/.ai-review-state.json").read_text(encoding="utf-8"))
        return state if isinstance(state, dict) else {}
    except (OSError, ValueError):
        return {}


def response_actions(path):
    try:
        response = json.loads(path.read_text(encoding="utf-8"))
        return {item["code"]: item for item in response.get("items", [])}
    except (OSError, ValueError, TypeError, KeyError):
        return {}


def main():
    if len(sys.argv) not in (6, 7):
        sys.exit("사용법: docker_ai_inputs.py COMMAND ROOT CODES REPORT EVIDENCE [FORCE_CODES]")
    command, root_arg, codes, report_arg, evidence_arg = sys.argv[1:6]
    force_codes = set(sys.argv[6].split(",")) if len(sys.argv) == 7 and sys.argv[6] else set()
    root, report = Path(root_arg), Path(report_arg)
    selected = codes.split(",") if codes else []
    map_file = root / "manifests/docker-ai-references.tsv"
    sources = (root / "collectors/docker/docker_items.sh").read_text(encoding="utf-8")
    sections = {}
    for match in re.finditer(r"(?ms)^([ \t]*)(UCDOK[0-9]{2})\(\) \{\n.*?^\1\}[ \t]*$", sources):
        sections[match[2]] = (match[0], sources.count("\n", 0, match.start()) + 1)
    rows = {}
    criteria_file = root / "references/04. Docker_UCDOK01-32_상세진단기준.csv"
    for line in criteria_file.read_text(encoding="utf-8").splitlines():
        fields = line.split("\t")
        if len(fields) in (14, 15, 16) and re.fullmatch(r"UCDOK[0-9]{2}", fields[3]):
            question = f"담당자 확인 질문(검토용): {fields[13]}"
            if len(fields) >= 15 and fields[14]:
                question += f"\n\n담당자 답변·검토 초안(참고용): {fields[14]}"
            # The last column is a human change record. Keep its date and summary out of AI and its review key.
            rows[fields[3]] = ("\t".join(fields[:15]), "\t".join(fields[i] for i in (3, 4, 5, 8)),
                               question, fields[4], fields[6])
    semantic_common_paths = (
        "collectors/docker/docker_env_common_v00.sh", "collectors/docker/docker_runtime.sh",
        "collectors/docker/docker_guidance.sh", "skills/docker-audit-cycle/SKILL.md",
    )
    semantic_common = {name: digest((root / name).read_bytes()) for name in semantic_common_paths}
    references = {code: [] for code in selected}
    document_fragments = {}
    input_fragments = {}
    for line in map_file.read_text(encoding="utf-8").splitlines()[1:]:
        scope, target, hint = line.split("\t", 2)
        affected = [code for code in selected if scope == "*" or code in scope.split(",")]
        if not affected:
            continue
        path = root / target
        if not path.is_file():
            continue
        source = read_reference(path)
        for code in affected:
            fragment = reference_fragment(source, target, code, *rows[code][3:5])
            if not fragment:
                continue
            references[code].append((target, hint))
            document_fragments[(code, target)] = digest(fragment.encode())
            input_fragments.setdefault(target, {})[fragment] = None
    if command == "references":
        for target, fragments in input_fragments.items():
            output = report / target
            output.parent.mkdir(parents=True, exist_ok=True)
            content = "\n\n".join(fragments)
            if target.endswith("신구대조표_docker.csv"):
                output_csv = io.StringIO()
                writer = csv.writer(output_csv, lineterminator="\n")
                for index, fragment in enumerate(fragments):
                    fragment_rows = list(csv.reader(io.StringIO(fragment)))
                    writer.writerows(fragment_rows if index == 0 else fragment_rows[4:])
                content = output_csv.getvalue()
            output.write_text(content, encoding="utf-8")
        return
    evidence = {}
    evidence_keys = {}
    if evidence_arg:
        xml = ET.parse(evidence_arg).getroot()
        for item in xml:
            code = (item.findtext("FILECODE") or "").strip()
            if code in selected:
                # Keep raw DATA and operational configuration in the source XML.
                evidence[code] = tuple((item.findtext(tag) or "").strip() for tag in ("RESULT", "STATUS"))
                evidence_keys[code] = digest(ET.tostring(item, encoding="utf-8"))
        if not evidence:
            sys.exit("제공한 XML에서 선택 항목의 RESULT/STATUS를 찾지 못했습니다.")

    keys = {}
    for code in selected:
        function, _ = sections[code]
        ref_keys = [(name, hint, document_fragments[(code, name)]) for name, hint in references[code]]
        payload = [semantic_common, rows[code][0], function, ref_keys, evidence_keys.get(code)]
        keys[code] = digest(json.dumps(payload, sort_keys=True).encode())
    if command == "select":
        state = load_state(root).get("items", {})
        reusable = {"APPLIED", "NO_CHANGE", "DEFERRED"}
        print(",".join(code for code in selected if code in force_codes or
                       state.get(code, {}).get("key") != keys[code] or
                       state.get(code, {}).get("state") not in reusable))
        return

    report.mkdir(parents=True, exist_ok=True)
    if command in {"save", "record"}:
        actions = response_actions(report / "AI-원본응답.txt")
        state_file = root / "reports/.ai-review-state.json"
        state = load_state(root)
        state.setdefault("version", 2)
        state.setdefault("items", {})
        if evidence_arg:
            state["evidence"] = str(Path(evidence_arg).resolve())
        now = datetime.now().astimezone().isoformat(timespec="seconds")
        receipt = {}
        for code in selected:
            item = actions.get(code)
            if not item:
                continue
            action = item.get("action")
            record = {
                "key": keys[code],
                "state": "APPLIED" if action == "CHANGE" else action,
                "source_action": action,
                "reason": item.get("reason", ""),
                "confirm": item.get("confirm", ""),
                "cycle": report.parents[1].name if report.name == "AI" else report.parent.name,
                "updated": now,
            }
            state["items"][code] = record
            receipt[code] = record
        write_json(state_file, state)
        write_json(report / "AI-검토-검증.json", receipt)
        return

    write_json(report / "AI-입력-SHA.json", keys)
    print("# AI 분석 입력\n\n대상: " + ", ".join(selected))
    print("\n## 참고 목록\n\n아래 자료는 필요한 경우에만 관련 행이나 문단을 확인합니다.")
    listed = {}
    for code in selected:
        for ref in references[code]:
            listed.setdefault(ref, []).append(code)
    for (target, hint), items in listed.items():
        print(f"- {', '.join(items)} · `{target}` · {hint}")
    print("\n## 선택 항목\n\n패치 대상: collectors/docker/docker_items.sh")
    cache_dir = root / "reports/.ai-context-cache"
    cache_dir.mkdir(parents=True, exist_ok=True)
    for code in selected:
        function, start = sections[code]
        # Line numbers describe the current source even if an earlier function grew.
        part_key = keys[code]
        part = cache_dir / f"{part_key}.md"
        if not part.exists():
            facts = " / ".join(evidence[code]) if code in evidence else "미제공"
            text = (f"### {code} (원본 {start}행)\n\n"
                    f"기준: {rows[code][1]}\n\n"
                    f"{rows[code][2]}\n\n"
                    f"제공된 XML RESULT/STATUS: {facts}\n\n"
                    f"```bash\n{function}\n```\n")
            try:
                with part.open("x", encoding="utf-8") as output:
                    output.write(text)
            except FileExistsError:
                pass
        print("\n" + part.read_text(encoding="utf-8"))


if __name__ == "__main__":
    main()
