#!/usr/bin/env python3
"""Validate Docker result layout and optionally compare unchanged judgments."""

import argparse
import re
import xml.etree.ElementTree as ET
from collections import Counter
from pathlib import Path


SECTIONS = ["[판정 기준]", "[수집]", "[현황]"]
REQUIRED = ("DATA", "RESULT", "STATUS", "RESULT_COMMENT")
STATUS_PREFIX = {"Y": "1", "N": "2", "I": "3"}


def items(path, require_evidence=False):
    elements = list(ET.parse(path).getroot())
    evidence = elements.pop() if elements and elements[-1].tag == "DATA" else None
    if require_evidence and evidence is None:
        raise SystemExit("마지막 설정 파일 증적이 누락되었습니다.")
    if evidence is not None:
        text = (evidence.text or "").lstrip("\n")
        if len(evidence) or not text.startswith("[DOCKER_CONFIG_FILES]\n"):
            raise SystemExit("마지막 DATA의 설정 파일 증적 형식 오류")
        if not re.search(r"(?m)^(?:\$ ls -ald -- |확인된 설정 파일 경로 없음$)", text):
            raise SystemExit("설정 파일 증적 또는 확인된 경로 없음 표시가 누락되었습니다.")
    return elements


def validate_status_numbers(path):
    source = Path(path).read_text(encoding="utf-8")
    functions = re.findall(r"(?ms)^([ \t]*)(UCDOK[0-9]{2})\(\) \{\n(.*?)^\1\}$", source)
    expected = [f"UCDOK{number:02}" for number in range(1, 33)]
    if [name for _, name, _ in functions] != expected:
        raise SystemExit("항목 소스에 UCDOK01~32 함수가 순서대로 있어야 합니다.")
    for _, name, body in functions:
        numbers = [number for _, number in re.findall(r"""\bSTATUS=(['"]?)([123][0-9]{2})\1(?=[\s;)]|$)""", body)]
        repeated = sorted(number for number, count in Counter(numbers).items() if count > 1)
        if repeated:
            raise SystemExit(f"항목 함수의 중복 STATUS: {name}/{', '.join(repeated)}")


def code(item):
    return item.findtext("FILECODE", "").strip()


def judgment(item):
    return tuple(item.findtext(tag, "").strip() for tag in ("RESULT", "STATUS"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("result")
    parser.add_argument("codes")
    parser.add_argument("--baseline")
    parser.add_argument("--require-evidence", "--require-reference", action="store_true")
    parser.add_argument("--items-source")
    parser.add_argument("--allow-judgment-changes", default="")
    args = parser.parse_args()
    result = items(args.result, args.require_evidence)
    if args.items_source:
        validate_status_numbers(args.items_source)
    expected = args.codes.split(",")
    if [code(item) for item in result] != expected:
        raise SystemExit(f"XML 항목·순서 불일치: 기대 {expected}, 실제 {[code(item) for item in result]}")
    for item in result:
        item_code = code(item)
        for field in REQUIRED:
            if not item.findtext(field, "").strip():
                raise SystemExit(f"필수 태그 누락 또는 공란: {item_code}/{field}")
        result_code, status = judgment(item)
        prefix = STATUS_PREFIX.get(result_code)
        if prefix is None or not re.fullmatch(rf"{prefix}[0-9]{{2}}", status):
            raise SystemExit(f"RESULT·STATUS 조합 오류: {item_code}/{result_code}/{status}")
        data_lines = [line.strip() for line in item.findtext("DATA", "").splitlines()]
        headings = [(index, line) for index, line in enumerate(data_lines) if line in SECTIONS]
        found = [line for _, line in headings]
        if found != SECTIONS:
            raise SystemExit(f"CDATA 섹션 순서 또는 중복: {item_code}/{found}")
        criteria = data_lines[headings[0][0] + 1:headings[1][0]]
        rules = [" ".join(line.split()) for line in criteria if line]
        if not rules or len(rules) != len(set(rules)):
            raise SystemExit(f"판정 기준 공란 또는 동일 문구 중복: {item_code}")
        if any(re.search(r"문구는 [“\"']|CDATA에는|RESULT_COMMENT에만", line) for line in criteria):
            raise SystemExit(f"출력 작성 지시가 판정 기준에 포함됨: {item_code}")
        comment = item.findtext("RESULT_COMMENT", "").strip()
        if comment.startswith("[인터뷰]") and not re.search(r"확인이 필요합니다\.?$", comment):
            raise SystemExit(f"인터뷰 요청 문구 형식 불일치: {item_code}")
        if comment in data_lines:
            raise SystemExit(f"종합 판정 문구 중복: {item_code}")
        if any("[" in line or "]" in line for line in data_lines[headings[2][0] + 1:]):
            raise SystemExit(f"현황에 이스케이프하지 않은 대괄호: {item_code}")
    if args.baseline:
        # Older snapshots may contain evidence tags that current output no longer generates.
        baseline = [item for item in ET.parse(args.baseline).getroot() if code(item)]
        if [code(item) for item in baseline] != expected:
            raise SystemExit("변경 전 XML의 항목 범위 또는 순서 불일치")
        allowed = set(filter(None, args.allow_judgment_changes.split(",")))
        if allowed.difference(expected):
            raise SystemExit("판정 변경 허용 항목이 검증 범위에 없습니다.")
        for before, after in zip(baseline, result):
            if judgment(before) != judgment(after):
                difference = f"{code(after)} {judgment(before)} → {judgment(after)}"
                if code(after) not in allowed:
                    raise SystemExit(f"판정 회귀: {difference}")
                print(f"판정 변경: {difference}")
        print(f"judgment_unchanged={len(result) - len(allowed)}")
    print("xml=ok")
    print(f"prcc_count={len(result)}")
    print(f"data_count={len(result)}")
    print(f"result_count={len(result)}")
    print(f"status_count={len(result)}")
    print(f"comment_count={len(result)}")


if __name__ == "__main__":
    main()
