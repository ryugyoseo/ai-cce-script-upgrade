"""Retain observed Docker decisions and add compact examples to the generated TSV."""

import argparse
from datetime import datetime, timedelta, timezone
import fcntl
import json
from pathlib import Path
import re
import tempfile
import xml.etree.ElementTree as ET


OUTCOMES = (("Y", "양호", "1"), ("N", "취약", "2"), ("I", "인터뷰", "3"))
PREFIXES = {code: prefix for code, _, prefix in OUTCOMES}
KINDS = ("VM 직접 실행", "자동화 실행", "모의 환경")
ITEM_CODE = re.compile(r"UCDOK(?:0[1-9]|[12][0-9]|3[0-2])")
ZONE = timezone(timedelta(hours=9))


def read_history(path):
    return json.loads(path.read_text(encoding="utf-8")) if path.is_file() else {}


def observations(xml, kind, environment):
    modified = datetime.fromtimestamp(xml.stat().st_mtime, ZONE)
    seen = set()
    for item in ET.parse(xml).getroot():
        code = (item.findtext("FILECODE") or "").strip()
        if not ITEM_CODE.fullmatch(code):
            continue
        result = (item.findtext("RESULT") or "").strip()
        status = (item.findtext("STATUS") or "").strip()
        comment = " ".join((item.findtext("RESULT_COMMENT") or "").split())
        if code in seen or result not in PREFIXES or not re.fullmatch(PREFIXES[result] + r"\d{2}", status):
            raise ValueError(f"{xml.name}: {code} 판정 또는 상태 불일치")
        seen.add(code)
        yield code, result, {"kind": kind, "environment": environment, "status": status,
                             "comment": comment, "seen": modified.isoformat(timespec="seconds")}


def record(state, kind, environment, xmls):
    entries = [entry for xml in xmls for entry in observations(xml, kind, environment)]
    if not entries:
        return
    state.parent.mkdir(parents=True, exist_ok=True)
    with state.with_suffix(".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        history = read_history(state)
        changed = False
        for code, result, example in entries:
            examples = history.setdefault(code, {}).setdefault(result, [])
            signature = ("kind", "environment", "status", "comment")
            prior = next((entry for entry in examples
                          if all(entry[key] == example[key] for key in signature)), None)
            if prior is None:
                examples.append(example)
                changed = True
            elif example["seen"] > prior["seen"]:
                prior["seen"] = example["seen"]
                changed = True
        if changed:
            with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=state.parent,
                                             prefix=f".{state.name}.", delete=False) as target:
                json.dump(history, target, ensure_ascii=False, indent=2, sort_keys=True)
                target.write("\n")
            Path(target.name).replace(state)


def render(state, tsv):
    history = read_history(state)
    lines = tsv.read_text(encoding="utf-8").splitlines()
    lines[0] += "\t출처별 최신 관측 사례. 전체 사례는 별도 누적 파일에 보관"
    lines[1] += "\tXML 판정 사례 (양호 → 취약 → 인터뷰)"
    for index, line in enumerate(lines[2:], start=2):
        code = line.split("\t")[3]
        groups = []
        for result, label, _ in OUTCOMES:
            cases = history.get(code, {}).get(result, [])
            examples = []
            for kind in KINDS:
                latest = max((case for case in cases if case["kind"] == kind),
                             key=lambda case: case["seen"], default=None)
                if latest:
                    examples.append(
                        f'{latest["kind"]} {latest["environment"]} {latest["seen"][:10]} '
                        f'{result}/{latest["status"]} {latest["comment"]}'
                    )
            groups.append(f'{label}: {" / ".join(examples) or "미수집"}')
        lines[index] += "\t" + " | ".join(groups)
    tsv.write_text("\n".join(lines) + "\n", encoding="utf-8")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    subcommands = parser.add_subparsers(dest="command", required=True)
    collector = subcommands.add_parser("record")
    collector.add_argument("state", type=Path)
    collector.add_argument("kind", choices=KINDS)
    collector.add_argument("environment")
    collector.add_argument("xml", type=Path, nargs="+")
    renderer = subcommands.add_parser("render")
    renderer.add_argument("state", type=Path)
    renderer.add_argument("tsv", type=Path)
    args = parser.parse_args()
    if args.command == "record":
        record(args.state, args.kind, args.environment, args.xml)
    else:
        render(args.state, args.tsv)


if __name__ == "__main__":
    main()
