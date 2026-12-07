#!/usr/bin/env bash

set -u
CYCLE_STARTED_SECONDS=$SECONDS

TOOL_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(CDPATH= cd -- "$TOOL_DIR/.." && pwd)"
HISTORY_FILE="$ROOT_DIR/references/02. 자동화 수행 이력.md"
MANIFEST_FILE="$ROOT_DIR/manifests/docker-ucdok.tsv"
AUTOMATION_ID="$(date +%Y%m%d_%H%M%S)"
DATE_HEADER="$(date +%Y)년 $((10#$(date +%m)))월 $((10#$(date +%d)))일"
AUTOMATION_RELEASE_VERSION="${AUTOMATION_RELEASE_VERSION:-2.1}"
PREVIOUS_RELEASE_VERSION='2.0'
BASELINE_RELEASE_VERSION='1.5'
AUTOMATION_MODE="${AUTOMATION_MODE:-review}"
AUTOMATION_ITEMS="${AUTOMATION_ITEMS:-}"
AUTOMATION_OUTPUT_SCOPE="${AUTOMATION_OUTPUT_SCOPE:-}"
AUTOMATION_AI_COMMAND="${AUTOMATION_AI_COMMAND:-}"
REPORT_DIR="$ROOT_DIR/reports/automation_$AUTOMATION_ID"
REFERENCE_DIR="$REPORT_DIR/참조"
AI_DIR="$REFERENCE_DIR/AI"
PATCH_DIR="$REFERENCE_DIR/적용"
LOG_DIR="$REFERENCE_DIR/로그"
BUILD_LOG="$LOG_DIR/build.log"
BUILD_ERR="$LOG_DIR/build.err"
SYNTAX_LOG="$LOG_DIR/syntax.log"
MANIFEST_AUDIT_LOG="$LOG_DIR/manifest-audit.log"
RUN_LOG="$LOG_DIR/run.log"
RUN_ERR="$LOG_DIR/run.err"
XML_VALIDATION_LOG="$LOG_DIR/xml-validation.log"
MARKDOWN_VALIDATION_LOG="$LOG_DIR/markdown-validation.log"
RESULT_COPY=''
SCRIPT_COPY="$REPORT_DIR/docker_script_version_00.sh"
PROPOSAL_FILE="$REPORT_DIR/고도화 제안서.md"
INPUT_PROPOSAL_FILE="${AUTOMATION_PROPOSAL_FILE:-}"
PROPOSAL_PATCH_FILE="$PATCH_DIR/승인-패치.diff"
PROPOSAL_APPLY_LOG="$LOG_DIR/제안-적용.log"
AI_CONTEXT_FILE="$AI_DIR/분석입력-AI(컨텍스트).md"
AI_PROMPT_FILE="$AI_DIR/실행요청-AI.md"
AI_PROPOSAL_FILE="$AI_DIR/원본제안-AI(생성-판정-수정-제안).md"
AI_RESPONSE_FILE="$AI_DIR/AI-원본응답.txt"
AI_SCHEMA="$TOOL_DIR/docker_ai_response.schema.json"
AI_LOG="$LOG_DIR/AI-실행.log"
AI_REVIEW_LIST_FILE="$AI_DIR/재검토-대상.txt"
AI_WORK_DIR=""
INPUT_PROPOSAL_COPY="$PATCH_DIR/사용자-제출원문.txt"
TEST_DIR=""
RESULT_FILE=""
BUILD_BACKUP=""
MISSING_CODES=""
SELECTED_CODES=""
SELECTED_CODES_CSV=""
ALL_CODES_CSV=""
RUN_CODES_CSV=""
SELECTED_ITEM_COUNT=0
RUN_ITEM_COUNT=0
INPUT_PROPOSAL_SOURCE="${AUTOMATION_PROPOSAL_FILE:-}"
FAILURE_REASON=""
CYCLE_STATUS='진행중'
HISTORY_UPDATED=false
PROPOSAL_STATUS='자동 생성·검토 대기'
AI_PLAN_SUMMARY=''
AI_CALL_COUNT=0
AI_ELAPSED_SECONDS=0
AI_LOG_TOKENS=''
AI_SKILL_PATH='skills/docker-audit-cycle/SKILL.md'
AI_REUSED_CODES=''
AI_EVIDENCE_XML="${AUTOMATION_EVIDENCE_XML:-}"
AI_CHANGE_SCOPE="${AUTOMATION_CHANGE_SCOPE:-full}"
AI_FORCE_REVIEW="${AUTOMATION_FORCE_REVIEW:-0}"
AI_FORCE_ITEMS="${AUTOMATION_REVIEW_ITEMS:-}"
REQUESTED_CODES_CSV=''
PROPOSAL_BACKUPS=''
AI_ACTIVE=false
AI_VALIDATED=false
AI_REUSED_PROPOSAL=false
AI_SOURCE_SHA=''
PATCH_APPLIED=false
ITEM_HISTORY_SOURCES=()
XML_VALIDATED=false
REPORT_ARCHIVE_LOG="$LOG_DIR/report-archive.log"

search_quiet() {
    local PATTERN="$1" FILE_PATH="$2" SEARCH_MODE="${3:-regex}"
    if command -v rg >/dev/null 2>&1; then
        if [ "$SEARCH_MODE" = 'fixed' ]; then
            rg -Fq -- "$PATTERN" "$FILE_PATH"
        else
            rg -q -- "$PATTERN" "$FILE_PATH"
        fi
    elif [ "$SEARCH_MODE" = 'fixed' ]; then
        grep -Fq -- "$PATTERN" "$FILE_PATH"
    else
        grep -Eq -- "$PATTERN" "$FILE_PATH"
    fi
}

search_line_number() {
    local PATTERN="$1" FILE_PATH="$2"
    if command -v rg >/dev/null 2>&1; then
        rg -n -m1 -- "$PATTERN" "$FILE_PATH"
    else
        grep -En -m1 -- "$PATTERN" "$FILE_PATH"
    fi
}

search_exact_line() {
    local LINE="$1" FILE_PATH="$2"
    if command -v rg >/dev/null 2>&1; then
        rg -Fqx -- "$LINE" "$FILE_PATH"
    else
        grep -Fqx -- "$LINE" "$FILE_PATH"
    fi
}

proposal_approval_state() {
    if [[ "$AUTOMATION_MODE" == ai || "$AUTOMATION_MODE" == ai-review ]]; then
        printf '대기'
        return
    fi
    if [ -n "$INPUT_PROPOSAL_FILE" ] && [ -r "$INPUT_PROPOSAL_FILE" ] && \
        ! search_quiet '^[[:space:]]*- (판정 기준 변경|수집·파싱·DATA 변경|적용 사유·참고자료 버전): 대기$' "$INPUT_PROPOSAL_FILE"; then
        printf '수행'
    else
        printf '대기'
    fi
}

normalize_cycle_options() {
    local RAW_ITEM NORMALIZED_ITEM ITEM_NUMBER
    ALL_CODES_CSV=$(awk -F '\t' 'NR > 2 { if (count++) printf ","; printf "%s", $4 }' "$MANIFEST_FILE")
    case "$AUTOMATION_MODE" in
        ai|ai-review|user|review) ;;
        *) fail "AUTOMATION_MODE는 ai, ai-review, user, review 중 하나여야 합니다: $AUTOMATION_MODE" ;;
    esac
    if [ -z "$AUTOMATION_OUTPUT_SCOPE" ]; then
        if [ -n "$AUTOMATION_ITEMS" ]; then
            AUTOMATION_OUTPUT_SCOPE='selected'
        else
            AUTOMATION_OUTPUT_SCOPE='all'
        fi
    fi
    case "$AUTOMATION_OUTPUT_SCOPE" in
        all|selected) ;;
        *) fail "AUTOMATION_OUTPUT_SCOPE는 all 또는 selected여야 합니다: $AUTOMATION_OUTPUT_SCOPE" ;;
    esac
    SELECTED_CODES=''
    if [ -z "$AUTOMATION_ITEMS" ]; then
        SELECTED_CODES_CSV="$ALL_CODES_CSV"
    else
        for RAW_ITEM in ${AUTOMATION_ITEMS//,/ }; do
            if [[ "$RAW_ITEM" =~ ^UCDOK[0-9]{2}$ ]]; then
                NORMALIZED_ITEM="$RAW_ITEM"
            elif [[ "$RAW_ITEM" =~ ^[0-9]{1,2}$ ]]; then
                ITEM_NUMBER=$((10#$RAW_ITEM))
                (( ITEM_NUMBER >= 1 && ITEM_NUMBER <= 32 )) || fail "AUTOMATION_ITEMS의 번호가 범위를 벗어났습니다: $RAW_ITEM"
                printf -v NORMALIZED_ITEM 'UCDOK%02d' "$ITEM_NUMBER"
            else
                fail "AUTOMATION_ITEMS 형식이 올바르지 않습니다: $RAW_ITEM"
            fi
            awk -F '\t' -v code="$NORMALIZED_ITEM" 'NR > 2 && $4 == code { found=1 } END { exit(found ? 0 : 1) }' "$MANIFEST_FILE" || fail "기준 TSV에 없는 항목입니다: $NORMALIZED_ITEM"
            case ",$SELECTED_CODES_CSV," in
                *",$NORMALIZED_ITEM,"*) ;;
                *)
                    if [ -n "$SELECTED_CODES_CSV" ]; then
                        SELECTED_CODES_CSV="$SELECTED_CODES_CSV,$NORMALIZED_ITEM"
                    else
                        SELECTED_CODES_CSV="$NORMALIZED_ITEM"
                    fi
                    ;;
            esac
        done
    fi
    [ -n "$SELECTED_CODES_CSV" ] || fail '실행할 UCDOK 항목이 없습니다.'
    SELECTED_CODES_CSV=$(awk -F, -v want=",$SELECTED_CODES_CSV," '
        { for (i=1; i<=NF; i++) if (index(want, "," $i ",")) {
            printf "%s%s", count++ ? "," : "", $i
        }}
    ' <<< "$ALL_CODES_CSV")
    SELECTED_CODES="${SELECTED_CODES_CSV//,/ }"
    REQUESTED_CODES_CSV="$SELECTED_CODES_CSV"
    if [ "$AUTOMATION_OUTPUT_SCOPE" = 'selected' ]; then
        RUN_CODES_CSV="$SELECTED_CODES_CSV"
    else
        RUN_CODES_CSV="$ALL_CODES_CSV"
    fi
    SELECTED_ITEM_COUNT=$(awk -F ',' '{ print NF }' <<< "$SELECTED_CODES_CSV")
    RUN_ITEM_COUNT=$(awk -F ',' '{ print NF }' <<< "$RUN_CODES_CSV")
}

find_latest_evidence_xml() {
    local CANDIDATE SCRIPT SNAPSHOT_SHA CURRENT_SHA CODE COMPLETE
    CURRENT_SHA=$(sha256sum "$ROOT_DIR/docker_script_version_00.sh" 2>/dev/null | awk '{print $1}')
    [ -n "$CURRENT_SHA" ] || return 1
    CANDIDATE=$(python3 - "$ROOT_DIR/reports/.ai-review-state.json" <<'PY'
import json, sys
try:
    print(json.load(open(sys.argv[1], encoding="utf-8")).get("evidence", ""))
except (OSError, ValueError):
    pass
PY
    )
    if [ -n "$CANDIDATE" ] && [ -f "$CANDIDATE" ]; then
        SCRIPT="${CANDIDATE%/*}/docker_script_version_00.sh"
        [ -f "$SCRIPT" ] || SCRIPT="${CANDIDATE%/*}/docker_script_1.5.sh"
        if [ -f "$SCRIPT" ] && [ "$(sha256sum "$SCRIPT" | awk '{print $1}')" = "$CURRENT_SHA" ]; then
            printf '%s\n' "$CANDIDATE"
            return 0
        fi
    fi
    while IFS= read -r CANDIDATE; do
        SCRIPT="${CANDIDATE%/*}/docker_script_version_00.sh"
        [ -f "$SCRIPT" ] || SCRIPT="${CANDIDATE%/*}/docker_script_1.5.sh"
        [ -f "$SCRIPT" ] || continue
        SNAPSHOT_SHA=$(sha256sum "$SCRIPT" 2>/dev/null | awk '{print $1}')
        [ "$SNAPSHOT_SHA" = "$CURRENT_SHA" ] || continue
        COMPLETE=true
        if ! python3 - "$CANDIDATE" "$REQUESTED_CODES_CSV" <<'PY'
import sys
import xml.etree.ElementTree as ET
codes = {code.strip() for code in sys.argv[2].split(",") if code.strip()}
found = {(node.findtext("FILECODE") or "").strip() for node in ET.parse(sys.argv[1]).getroot()}
raise SystemExit(0 if codes <= found else 1)
PY
        then
            COMPLETE=false
        fi
        if [ "$COMPLETE" = true ]; then
            printf '%s\n' "$CANDIDATE"
            return 0
        fi
    done < <(find "$ROOT_DIR/reports" -mindepth 2 -maxdepth 2 -type f -name '*.xml' -printf '%T@ %p\n' 2>/dev/null | sort -nr | cut -d' ' -f2-)
    return 1
}

write_ai_context() {
    python3 "$TOOL_DIR/docker_ai_inputs.py" render "$ROOT_DIR" "$SELECTED_CODES_CSV" "$AI_DIR" "$AI_EVIDENCE_XML" > "$AI_CONTEXT_FILE" ||
        fail '선택 항목의 AI 분석 입력을 만들지 못했습니다.'
    if [ -r "$INPUT_PROPOSAL_COPY" ]; then
        {
            printf '\n## 사용자 제출 내용\n\n'
            python3 "$TOOL_DIR/docker_cycle_proposal.py" request "$INPUT_PROPOSAL_COPY" "$SELECTED_CODES_CSV"
        } >> "$AI_CONTEXT_FILE" || fail '사용자 제출 내용을 분석 입력에 추가하지 못했습니다.'
    fi
}

find_codex_command() {
    local CODEX_COMMAND CODEX_HOME_PATH CODEX_SEARCH_ROOT
    CODEX_COMMAND=$(command -v codex 2>/dev/null || true)
    if [ -n "$CODEX_COMMAND" ] && [ -x "$CODEX_COMMAND" ]; then
        printf '%s\n' "$CODEX_COMMAND"
        return 0
    fi
    CODEX_HOME_PATH="${HOME:-}"
    [ -n "$CODEX_HOME_PATH" ] || return 1
    for CODEX_SEARCH_ROOT in \
        "$CODEX_HOME_PATH/.vscode-server/extensions" \
        "$CODEX_HOME_PATH/.vscode-server-insiders/extensions"; do
        [ -d "$CODEX_SEARCH_ROOT" ] || continue
        CODEX_COMMAND=$(find "$CODEX_SEARCH_ROOT" -type f -name codex -perm -111 -print 2>/dev/null | sort -V | tail -n 1)
        if [ -n "$CODEX_COMMAND" ] && [ -x "$CODEX_COMMAND" ]; then
            printf '%s\n' "$CODEX_COMMAND"
            return 0
        fi
    done
    return 1
}

normalize_ai_proposal_markdown() {
    python3 - "$1" <<'PY'
import re
import sys
from pathlib import Path

path = Path(sys.argv[1])
body = path.read_text(encoding="utf-8-sig").strip()
heading = re.compile(r"^(?:## 판정 변경표|\*\*## 판정 변경표\*\*)[ \t]*$", re.M)
opening = re.search(r"^(`{3,}|~{3,})(?:markdown|md)?[ \t]*\n(?=\s*(?:\*\*)?## 판정 변경표)", body, re.M | re.I)
if opening and not heading.search(body[:opening.start()]):
    fence = opening.group(1)
    closing = re.search(r"^" + re.escape(fence) + r"[ \t]*\Z", body, re.M)
    if closing:
        body = body[opening.end():closing.start()].strip()

lines = body.splitlines()
if not lines or not heading.fullmatch(lines[0]):
    sys.exit("AI 제안서 첫 줄에 Markdown 제목 '## 판정 변경표'가 필요합니다.")

table_header = re.compile(r"[ ]{0,3}\|(?:(?:\\.|[^|\\\n])*\|){5}[ \t]*")
table_rule = re.compile(r"\|(?:[ \t]*:?-{3,}:?[ \t]*\|){5}")
in_fence = None
table_found = False
for index, line in enumerate(lines[1:], start=1):
    marker = re.match(r"^[ \t]{0,3}(`{3,}|~{3,})(.*)$", line)
    if marker:
        fence, suffix = marker.groups()
        if in_fence is None:
            in_fence = fence
        elif fence.startswith(in_fence) and not suffix.strip():
            in_fence = None
        continue
    if in_fence is not None:
        continue
    # Only a peer or parent heading ends the judgment section. Item headings
    # such as ### UCDOK01 may each introduce their own table.
    if re.match(r"^[ \t]{0,3}#{1,2}[ \t]+", line):
        break
    if not table_header.fullmatch(line) or index + 2 >= len(lines):
        continue
    if table_rule.fullmatch(lines[index + 1].strip()) and table_header.fullmatch(lines[index + 2]):
        table_found = True
        if index > 1 and lines[index - 1].strip():
            lines.insert(index, "")
        break

if not table_found:
    sys.exit("AI 제안서의 '판정 변경표' 섹션에 렌더링 가능한 5열 Markdown 표가 필요합니다.")

lines[0] = "## 판정 변경표"
path.write_text("\n".join(lines) + "\n", encoding="utf-8")
PY
}

run_ai_adapter() {
    local RETRY_CONTEXT="${1:-}"
    local AI_STARTED_SECONDS AI_EXIT_STATUS=0
    if [ -z "$AUTOMATION_AI_COMMAND" ]; then
        AUTOMATION_AI_COMMAND=$(find_codex_command || true)
    fi
    [ -n "$AUTOMATION_AI_COMMAND" ] || fail 'AI 모드에 사용할 codex 또는 AUTOMATION_AI_COMMAND가 없습니다.'
    [ -x "$AUTOMATION_AI_COMMAND" ] || fail "AUTOMATION_AI_COMMAND를 실행할 수 없습니다: $AUTOMATION_AI_COMMAND"
    AI_WORK_DIR=$(mktemp -d /tmp/docker-ai-input.XXXXXX) || fail 'AI 입력 작업공간을 만들지 못했습니다.'
    mkdir -p "$AI_WORK_DIR/skills/docker-audit-cycle" || fail 'AI 입력 디렉터리를 만들지 못했습니다.'
    cp -- "$AI_CONTEXT_FILE" "$AI_WORK_DIR/분석입력.md" || fail 'AI 분석 입력을 격리하지 못했습니다.'
    cp -- "$AI_SCHEMA" "$AI_WORK_DIR/응답스키마.json" || fail 'AI 응답 스키마를 격리하지 못했습니다.'
    cp -- "$ROOT_DIR/$AI_SKILL_PATH" "$AI_WORK_DIR/skills/docker-audit-cycle/SKILL.md" || fail 'AI 스킬을 격리하지 못했습니다.'
    python3 "$TOOL_DIR/docker_ai_inputs.py" references "$ROOT_DIR" "$SELECTED_CODES_CSV" "$AI_WORK_DIR" '' ||
        fail '선택 항목의 참고자료 발췌를 준비하지 못했습니다.'
    {
        printf '%s\n' '선택된 Docker 진단 함수만 검토하십시오.' '분석 입력: 분석입력.md' 'Skill: skills/docker-audit-cycle/SKILL.md'
        printf '%s\n' '응답 스키마: 응답스키마.json' 'JSON으로만 응답하십시오. 선택 항목마다 한 행을 작성하십시오.'
        printf '%s\n' '근거가 분명한 변경은 CHANGE, 차이가 없으면 NO_CHANGE, 근거가 부족하면 DEFERRED로 표시하십시오.'
        printf '%s\n' '모호한 요청이 있으면 해당 항목을 DEFERRED로 두고 confirm에 질문을 적으십시오. 항목을 식별할 수 없으면 unassigned에 적으십시오.'
        printf '%s\n' 'CHANGE에만 동일 선언·들여쓰기의 완전한 Bash 함수 하나를 function에 넣으십시오. 파일을 직접 수정하지 마십시오.'
        printf '%s\n' '현재 AI 입력 작업공간 밖을 탐색하지 마십시오. 상위 디렉터리, reports, 로그, 이력 및 backup은 읽지 마십시오.'
        if [ "$AUTOMATION_MODE" = 'user' ]; then
            printf '%s\n' '사용자가 실제로 요청한 변경만 검토하십시오. 이전 제안서에서 적용 완료로 표시된 행은 과거 기록입니다. 아직 적용되지 않은 제안과 새 요청만 검토하십시오.'
        fi
        if [ "$AI_CHANGE_SCOPE" = 'xml-output' ]; then
            printf '%s\n' '승인 범위는 XML 표시입니다. 수집 명령, 판정 분기, RESULT·STATUS, 집계 계산을 유지하십시오.'
        fi
        if [ -n "$RETRY_CONTEXT" ]; then
            cp -- "$RETRY_CONTEXT" "$AI_WORK_DIR/재작성-입력.md" || fail 'AI 재작성 입력을 격리하지 못했습니다.'
            printf '%s\n' '직전 오류: 재작성-입력.md' '검증 오류를 고친 전체 항목을 반환하십시오.'
        fi
    } > "$AI_PROMPT_FILE"
    cp -- "$AI_PROMPT_FILE" "$AI_WORK_DIR/실행요청.md" || fail 'AI 실행 요청을 격리하지 못했습니다.'
    AI_STARTED_SECONDS=$SECONDS
    AI_CALL_COUNT=$((AI_CALL_COUNT + 1))
    if [ "$(basename -- "$AUTOMATION_AI_COMMAND")" = 'codex' ]; then
        "$AUTOMATION_AI_COMMAND" exec --ephemeral --sandbox read-only --cd "$AI_WORK_DIR" --skip-git-repo-check \
            --output-schema "$AI_WORK_DIR/응답스키마.json" -o "$AI_RESPONSE_FILE" "$(cat "$AI_WORK_DIR/실행요청.md")" >> "$AI_LOG" 2>&1 || AI_EXIT_STATUS=$?
    else
        AUTOMATION_AI_PROMPT="$AI_PROMPT_FILE" AUTOMATION_AI_SCHEMA="$AI_SCHEMA" \
            "$AUTOMATION_AI_COMMAND" "${RETRY_CONTEXT:-$AI_CONTEXT_FILE}" "$AI_RESPONSE_FILE" >> "$AI_LOG" 2>&1 || AI_EXIT_STATUS=$?
    fi
    AI_ELAPSED_SECONDS=$((AI_ELAPSED_SECONDS + SECONDS - AI_STARTED_SECONDS))
    [ "$AI_EXIT_STATUS" -eq 0 ] || fail "AI 분석·제안서 생성에 실패했습니다. 종료 코드: $AI_EXIT_STATUS"
    [ -s "$AI_RESPONSE_FILE" ] || fail 'AI가 원본 응답을 생성하지 않았습니다.'
}

write_proposal() {
    local REVIEW_STATE='제안 검토 전' APPLY_STATE='C 적용 전' RESULT_STATE='XML 미생성'
    local -a OPTIONS=()
    if [ "$AI_VALIDATED" = true ]; then
        REVIEW_STATE='AI 검토 완료'
        if [ "$AI_REUSED_PROPOSAL" = true ]; then
            REVIEW_STATE='AI 검토 완료(승인 대기 후보 재사용)'
        fi
    elif [ -n "$AI_REUSED_CODES" ] && [ "$AI_SKIP_CALL" = 1 ]; then
        REVIEW_STATE='이전 AI 검토 재사용'
    elif [ "$AI_ACTIVE" = true ] && [ -n "$FAILURE_REASON" ]; then
        REVIEW_STATE='AI 검토 실패'
    elif [ -s "$INPUT_PROPOSAL_COPY" ]; then
        REVIEW_STATE='사용자 제출 확인'
    fi
    if [ "$PATCH_APPLIED" = true ]; then
        APPLY_STATE='C 적용 완료'
        OPTIONS+=(--applied)
    elif [ "$XML_VALIDATED" = true ]; then
        APPLY_STATE='C 적용 변경 0건'
    elif [ "$CYCLE_STATUS" = '제안 생성 · 승인 대기' ]; then
        APPLY_STATE='C 적용 전 · 사용자 승인 대기'
    fi
    [ "$XML_VALIDATED" = false ] || RESULT_STATE='XML 검증 통과'
    [ -z "$RESULT_COPY" ] || OPTIONS+=(--result "$RESULT_COPY")
    OPTIONS+=(--cycle-status "$CYCLE_STATUS" --scope "$PROPOSAL_STATUS" --elapsed "$((SECONDS - CYCLE_STARTED_SECONDS))s")
    python3 "$TOOL_DIR/docker_cycle_proposal.py" public --output "$PROPOSAL_FILE" \
        --state "$REVIEW_STATE · $APPLY_STATE · $RESULT_STATE" --mode "$AUTOMATION_MODE" \
        --codes "$SELECTED_CODES_CSV" --reused "$AI_REUSED_CODES" --error "$FAILURE_REASON" \
        --response "$AI_RESPONSE_FILE" --original "$AI_PROPOSAL_FILE" --input "$INPUT_PROPOSAL_COPY" \
        --patch "$PROPOSAL_PATCH_FILE" --script "$SCRIPT_COPY" "${OPTIONS[@]}"
}

validate_ai_patch_plan() {
    python3 - "$AI_PROPOSAL_FILE" "$PROPOSAL_PATCH_FILE" "$ROOT_DIR/collectors/docker/docker_items.sh" "$SELECTED_CODES_CSV" "${AI_SOURCE_SHA:-}" <<'PY'
import difflib
import hashlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path

proposal, patch_file, source = map(Path, sys.argv[1:4])
selected = set(sys.argv[4].split(","))
lines = proposal.read_text(encoding="utf-8").splitlines()
source_bytes = source.read_bytes()
if sys.argv[5] and hashlib.sha256(source_bytes).hexdigest() != sys.argv[5]:
    sys.exit("AI 분석 이후 원본 소스가 변경됐습니다. 현재 소스 기준으로 다시 시작해야 합니다.")

def marked_section(name, required=False):
    begin, end = (f"<!-- AUTOMATION_{name}_{side} -->" for side in ("BEGIN", "END"))
    starts = [i for i, line in enumerate(lines) if line == begin]
    ends = [i for i, line in enumerate(lines) if line == end]
    if not required and not starts and not ends:
        return []
    if len(starts) != 1 or len(ends) != 1 or starts[0] >= ends[0]:
        sys.exit(f"{name} 구분자는 순서대로 한 쌍이 필요합니다.")
    return lines[starts[0] + 1:ends[0]]

plan = {}
for line in marked_section("PLAN", required=True):
    if not line.strip():
        continue
    row = re.fullmatch(r"(UCDOK[0-9]{2})\s*\|\s*(CHANGE|NO_CHANGE|DEFERRED)\s*\|\s*(\S.*)", line.strip())
    if not row or row[1] not in selected or row[1] in plan:
        sys.exit(f"잘못되거나 중복된 AI 처리 계획 행: {line}")
    plan[row[1]] = row[2]
if selected != plan.keys():
    sys.exit("AI 처리 계획 누락: " + ", ".join(sorted(selected - plan.keys())))

changes = {code for code, action in plan.items() if action == "CHANGE"}
patch_lines = marked_section("PATCH")
patch_text = patch_file.read_text(encoding="utf-8")
headers = ["--- a/collectors/docker/docker_items.sh", "+++ b/collectors/docker/docker_items.sh"]
function = re.compile(rb"(?ms)^([ \t]*)(UCDOK[0-9]{2})\(\) \{\n.*?^\1\}[ \t]*$")
replacement_marker = re.compile(r"<!-- AUTOMATION_REPLACE_(BEGIN|END) (UCDOK[0-9]{2}) -->")
replacements = {}
opened = None
for index, line in enumerate(lines):
    if not line.startswith("<!-- AUTOMATION_REPLACE_"):
        continue
    marker = replacement_marker.fullmatch(line)
    if not marker:
        sys.exit(f"잘못된 함수 교체 구분자: {line}")
    side, code = marker.groups()
    if side == "BEGIN":
        if opened or code in replacements:
            sys.exit(f"중첩 또는 중복 함수 교체 블록: {code}")
        opened = (code, index)
    else:
        if not opened or opened[0] != code:
            sys.exit(f"닫는 함수 교체 구분자가 일치하지 않습니다: {code}")
        candidate = "\n".join(lines[opened[1] + 1:index]).encode("utf-8")
        match = function.match(candidate)
        if not match or match.end() != len(candidate) or match[2].decode() != code:
            sys.exit(f"교체 블록에는 해당 Bash 함수 하나만 있어야 합니다: {code}")
        replacements[code] = candidate
        opened = None
if opened:
    sys.exit(f"함수 교체 블록이 닫히지 않았습니다: {opened[0]}")
if replacements:
    if patch_lines or patch_text or set(replacements) != changes:
        sys.exit("함수 교체 방식은 CHANGE와 일치해야 하며 unified diff와 함께 제출할 수 없습니다.")
    originals = {match[2].decode(): match for match in function.finditer(source_bytes)}
    for code in replacements:
        match = originals.get(code)
        if not match or replacements[code].splitlines()[0] != match[0].splitlines()[0]:
            sys.exit(f"원본과 교체 함수의 이름 또는 선언 형식이 다릅니다: {code}")
    expected = function.sub(lambda match: replacements.get(match[2].decode(), match[0]), source_bytes)
    generated = b"".join(difflib.diff_bytes(
        difflib.unified_diff, source_bytes.splitlines(keepends=True), expected.splitlines(keepends=True),
        fromfile=headers[0][4:].encode(), tofile=headers[1][4:].encode(),
    ))
    if not generated:
        sys.exit("CHANGE 항목이 있지만 원본과 교체 함수가 동일합니다.")
    patch_file.write_bytes(generated)
    patch_text = generated.decode("utf-8")
    patch_lines = patch_text.splitlines()
if not changes and patch_text:
    sys.exit("CHANGE 항목 없이 diff가 제출됐습니다.")
if changes and not patch_text.strip():
    sys.exit("CHANGE 항목에 적용할 diff가 없습니다: " + ", ".join(sorted(changes)))
if patch_text:
    if patch_lines[:2] != headers or patch_text.splitlines() != patch_lines or [
        line for line in patch_lines if line.startswith(("--- ", "+++ ", "diff --git "))
    ] != headers or not any(line.startswith("@@ ") for line in patch_lines[2:]):
        sys.exit("AI diff는 단일 docker_items.sh unified diff여야 합니다.")

    with tempfile.TemporaryDirectory(prefix="docker-ai-patch.") as folder:
        staged = Path(folder) / source.name
        original = source_bytes
        staged.write_bytes(original)
        trial = subprocess.run(
            ["patch", "--batch", "--forward", "--fuzz=0", "--reject-file=-", str(staged)],
            input=patch_text.encode("utf-8"), stdout=sys.stderr, stderr=sys.stderr, cwd=folder,
        )
        if trial.returncode or subprocess.run(["bash", "-n", str(staged)], stderr=sys.stderr).returncode:
            sys.exit("격리된 소스에서 diff 적용 또는 Bash 문법 검증에 실패했습니다.")

        def split_source(content):
            bodies = {}
            def mask(match):
                code = match[2].decode()
                if code in bodies:
                    sys.exit(f"중복된 UCDOK 함수: {code}")
                bodies[code] = match[0]
                return match[1] + match[2]
            return function.sub(mask, content), bodies

        old_frame, old_bodies = split_source(original)
        new_frame, new_bodies = split_source(staged.read_bytes())
        if old_frame != new_frame or old_bodies.keys() != new_bodies.keys():
            sys.exit("AI diff가 UCDOK 함수 본문 밖을 변경합니다.")
        actual = {code for code in old_bodies if old_bodies[code] != new_bodies[code]}
        if actual != changes:
            sys.exit("CHANGE와 실제 수정 항목이 다릅니다. diff 항목: " + ", ".join(sorted(actual)))

print(f"변경 필요 {len(changes)}건 · 변경 불필요 {sum(x == 'NO_CHANGE' for x in plan.values())}건 · 보류 {sum(x == 'DEFERRED' for x in plan.values())}건")
PY
}

extract_proposal_patch() {
    awk '
        /<!-- AUTOMATION_PATCH_BEGIN -->/ { active=1; next }
        /<!-- AUTOMATION_PATCH_END -->/ { active=0; next }
        active { print }
    ' "$1" > "$PROPOSAL_PATCH_FILE"
}

prepare_ai_patch() {
    local VALIDATION_LOG="$LOG_DIR/AI-diff-검증.log"
    local FIRST_RESPONSE="$AI_DIR/AI-첫응답.txt"
    local FIRST_PATCH="$PATCH_DIR/AI-첫후보.diff"
    local RETRY_CONTEXT="$AI_DIR/AI-재작성-입력.md"
    local ATTEMPT
    for ATTEMPT in 1 2; do
        if [ -n "${AI_SOURCE_SHA:-}" ] && [ "$(sha256sum "$ROOT_DIR/collectors/docker/docker_items.sh" | awk '{print $1}')" != "$AI_SOURCE_SHA" ]; then
            fail 'AI 분석 이후 원본 소스가 변경되어 적용하지 않았습니다. 현재 소스 기준으로 다시 실행하십시오.'
        fi
        : > "$PROPOSAL_PATCH_FILE"
        : > "$AI_PROPOSAL_FILE"
        if render_ai_response > "$VALIDATION_LOG" 2>&1 &&
           extract_proposal_patch "$AI_PROPOSAL_FILE" &&
           AI_PLAN_SUMMARY=$(validate_ai_patch_plan 2>> "$VALIDATION_LOG"); then
            AI_VALIDATED=true
            return 0
        fi
        printf '\n[AI diff 검증 %s차 실패]\n' "$ATTEMPT" >> "$AI_LOG"
        sed -n '1,$p' "$VALIDATION_LOG" >> "$AI_LOG"
        if [ "$ATTEMPT" = 2 ]; then
            PROPOSAL_STATUS='AI diff 재작성 후에도 검증 실패 · 적용 0건'
            fail "AI diff 재작성 후에도 검증에 실패했습니다. 로그: $VALIDATION_LOG"
        fi
        PROPOSAL_STATUS='AI diff 첫 후보 검증 실패 · 재작성 중'
        mv -- "$AI_RESPONSE_FILE" "$FIRST_RESPONSE" || fail 'AI 첫 응답 보존에 실패했습니다.'
        cp -p -- "$PROPOSAL_PATCH_FILE" "$FIRST_PATCH" || fail 'AI 첫 diff 보존에 실패했습니다.'
        {
            printf '기존 분석 입력: %s\n' "$AI_CONTEXT_FILE"
            if [ "$(basename -- "$AUTOMATION_AI_COMMAND")" != 'codex' ]; then
                sed -n '1,$p' "$AI_CONTEXT_FILE"
            fi
            printf '\n## 첫 후보 재작성 요청\n\n'
            printf '첫 응답: %s\n첫 diff: %s\n' "$FIRST_RESPONSE" "$FIRST_PATCH"
            printf '%s\n' '검증 오류를 확인하고 선택된 전체 항목을 다시 제출하십시오.'
            printf '\n```text\n'
            sed -n '1,120p' "$VALIDATION_LOG"
            printf '```\n'
        } > "$RETRY_CONTEXT" || fail 'AI 재작성 입력 생성에 실패했습니다.'
        printf '[automation] AI diff 검증 실패 · 후보 한 번 재작성\n'
        run_ai_adapter "$RETRY_CONTEXT"
    done
}

render_ai_response() {
    if [ "$(basename -- "$AUTOMATION_AI_COMMAND")" != codex ] &&
       ! search_quiet '^[[:space:]]*\{' "$AI_RESPONSE_FILE"; then
        cp -- "$AI_RESPONSE_FILE" "$AI_PROPOSAL_FILE" &&
            normalize_ai_proposal_markdown "$AI_PROPOSAL_FILE"
        return
    fi
    python3 "$TOOL_DIR/docker_cycle_proposal.py" ai "$AI_RESPONSE_FILE" "$SELECTED_CODES_CSV" "$AI_PROPOSAL_FILE"
}

stage_ai_xml_patch() {
    local STAGE STAGE_RESULT BASELINE_RESULT='' PROFILE
    local -a ALLOW_CHANGES=()
    STAGE=$(mktemp -d /tmp/docker-ai-xml.XXXXXX) || return 1
    mkdir -p "$STAGE"/{collectors/docker,tools,references,before,after} || return 1
    cp -p "$ROOT_DIR"/collectors/docker/*.sh "$STAGE/collectors/docker/" || return 1
    cp -p "$TOOL_DIR"/{build_docker_script,convert_docker_reference_to_tsv}.sh \
        "$TOOL_DIR"/{run_docker_audit_lab,validate_docker_xml,docker_result_examples}.py "$STAGE/tools/" || return 1
    cp -p "$ROOT_DIR/references/04. Docker_UCDOK01-32_상세진단기준.csv" "$STAGE/references/" || return 1
    bash "$STAGE/tools/build_docker_script.sh" || return 1
    python3 "$STAGE/tools/run_docker_audit_lab.py" --output "$STAGE/lab-before" || return 1
    if [ "$AI_CHANGE_SCOPE" = 'xml-output' ]; then
        (cd "$STAGE/before" && DOCKER_EXECUTION_PROFILE=VM_GUEST DOCKER_AUDIT_ITEMS="$RUN_CODES_CSV" \
            bash "$STAGE/docker_script_version_00.sh") || return 1
        BASELINE_RESULT=$(find "$STAGE/before" -maxdepth 1 -type f -name 'Finance_Docker_*.xml' -print -quit)
        [ -n "$BASELINE_RESULT" ] || return 1
    else
        ALLOW_CHANGES=(--allow-judgment-changes "$SELECTED_CODES_CSV")
    fi
    patch --batch --forward --fuzz=0 -p1 -d "$STAGE" < "$PROPOSAL_PATCH_FILE" || return 1
    bash "$STAGE/tools/build_docker_script.sh" || return 1
    bash -n "$STAGE/docker_script_version_00.sh" || return 1
    python3 "$STAGE/tools/run_docker_audit_lab.py" --output "$STAGE/lab-after" || return 1
    if [[ ",$ALL_CODES_CSV," == *,UCDOK05,* ]]; then
        python3 "$STAGE/tools/run_docker_audit_lab.py" --rootless --output "$STAGE/lab-rootless" || return 1
    fi
    for PROFILE in 양호설정 취약설정; do
        python3 "$STAGE/tools/validate_docker_xml.py" "$STAGE/lab-after/$PROFILE-결과.xml" "$ALL_CODES_CSV" \
            --require-evidence --items-source "$STAGE/collectors/docker/docker_items.sh" \
            --baseline "$STAGE/lab-before/$PROFILE-결과.xml" "${ALLOW_CHANGES[@]}" || return 1
    done
    (cd "$STAGE/after" && DOCKER_EXECUTION_PROFILE=VM_GUEST DOCKER_AUDIT_ITEMS="$RUN_CODES_CSV" \
        bash "$STAGE/docker_script_version_00.sh") || return 1
    STAGE_RESULT=$(find "$STAGE/after" -maxdepth 1 -type f -name 'Finance_Docker_*.xml' -print -quit)
    [ -n "$STAGE_RESULT" ] || return 1
    if [ -n "$BASELINE_RESULT" ]; then
        python3 "$TOOL_DIR/validate_docker_xml.py" "$STAGE_RESULT" "$RUN_CODES_CSV" --require-evidence --baseline "$BASELINE_RESULT"
    else
        python3 "$TOOL_DIR/validate_docker_xml.py" "$STAGE_RESULT" "$RUN_CODES_CSV" --require-evidence
    fi
}

apply_input_proposal() {
    local PATCH_PATH TARGET_PATH BACKUP_PATH BACKUP_DIR STAMP
    if [ -z "$INPUT_PROPOSAL_FILE" ]; then
        return 0
    fi
    [ -r "$INPUT_PROPOSAL_FILE" ] || fail "입력 제안서를 읽을 수 없습니다: $INPUT_PROPOSAL_FILE"
    if [ "$AI_VALIDATED" = true ] && [ "$AUTOMATION_MODE" = 'ai' ]; then
        INPUT_PROPOSAL_SOURCE="$AI_PROPOSAL_FILE"
    fi
    if [ "${AUTOMATION_APPLY_PROPOSAL:-0}" != 1 ]; then
        if [ "$(proposal_approval_state)" = '수행' ]; then
            PROPOSAL_STATUS='사용자 승인 범위 기록(승인 패치 없음; 코드 의미 변경 미적용)'
        else
            PROPOSAL_STATUS='사용자 제출 제안서 보관·검토만 수행(자동 적용 안 함)'
        fi
        return 0
    fi
    command -v patch >/dev/null 2>&1 || fail '변경 없이 적용하려면 patch 명령이 필요합니다.'
    if [ ! -s "$PROPOSAL_PATCH_FILE" ]; then
        if [ "$AI_VALIDATED" = true ]; then
            PROPOSAL_STATUS="AI 패치 적용 0건 · $AI_PLAN_SUMMARY"
            return 0
        fi
        fail '적용 요청이지만 승인 패치가 비어 있습니다.'
    fi
    if [ "$AI_VALIDATED" = true ]; then
        stage_ai_xml_patch > "$LOG_DIR/AI-배포전-XML-검증.log" 2>&1 ||
            fail '격리 환경에서 AI 후보의 배포 전 XML 검증에 실패했습니다. AI-배포전-XML-검증.log를 확인하십시오.'
    fi
    while IFS= read -r PATCH_PATH; do
        [ -n "$PATCH_PATH" ] || continue
        case "$PATCH_PATH" in
            collectors/docker/*.sh|references/04.*.csv) ;;
            *) fail "허용되지 않은 제안 패치 경로입니다: $PATCH_PATH" ;;
        esac
        TARGET_PATH="$ROOT_DIR/$PATCH_PATH"
        BACKUP_PATH=''
        if [ -f "$TARGET_PATH" ]; then
            STAMP=$(date +%Y%m%d_%H%M%S)
            if [ "$PATCH_PATH" = 'collectors/docker/docker_env_common_v00.sh' ]; then
                BACKUP_DIR="$ROOT_DIR/backup/env_backup"
            else
                BACKUP_DIR="$ROOT_DIR/backup"
            fi
            mkdir -p "$BACKUP_DIR" || fail "제안 적용 전 백업 디렉터리 생성에 실패했습니다: $BACKUP_DIR"
            BACKUP_PATH="$BACKUP_DIR/$(basename "$TARGET_PATH")_${STAMP}_bak"
            cp -p "$TARGET_PATH" "$BACKUP_PATH" || fail "제안 적용 전 백업에 실패했습니다: $TARGET_PATH"
            PROPOSAL_BACKUPS="$PROPOSAL_BACKUPS $BACKUP_PATH"
        fi
        ITEM_HISTORY_SOURCES+=("$PATCH_PATH" "$BACKUP_PATH")
    done < <(awk '/^(---|\+\+\+) [ab]\// { path=$2; sub(/^[ab]\//, "", path); print path }' "$PROPOSAL_PATCH_FILE" | sort -u)
    if ! patch --batch --forward --fuzz=0 --dry-run -p1 -d "$ROOT_DIR" < "$PROPOSAL_PATCH_FILE" > "$PROPOSAL_APPLY_LOG" 2>&1; then
        fail '승인 제안 패치의 사전 적용 검증에 실패했습니다.'
    fi
    if [[ "$AI_VALIDATED" == true && -n "${AI_SOURCE_SHA:-}" ]] &&
       [ "$(sha256sum "$ROOT_DIR/collectors/docker/docker_items.sh" | awk '{print $1}')" != "$AI_SOURCE_SHA" ]; then
        fail 'AI 분석 이후 원본 소스가 변경되어 적용하지 않았습니다.'
    fi
    patch --batch --forward --fuzz=0 -p1 -d "$ROOT_DIR" < "$PROPOSAL_PATCH_FILE" >> "$PROPOSAL_APPLY_LOG" 2>&1 || fail '승인 제안 패치 적용에 실패했습니다.'
    PATCH_APPLIED=true
    if [ "$AI_VALIDATED" = true ]; then
        PROPOSAL_STATUS="AI diff 적용 완료 · $AI_PLAN_SUMMARY"
    else
        PROPOSAL_STATUS='사용자 승인 제안서 변경 없이 적용'
    fi
}

validate_markdown_files() {
    local FILE_PATH CHECK_LINKS
    : > "$MARKDOWN_VALIDATION_LOG"
    for FILE_PATH in \
        "$AI_CONTEXT_FILE" \
        "$AI_PROMPT_FILE" \
        "$AI_PROPOSAL_FILE" \
        "$PROPOSAL_FILE"; do
        [ -f "$FILE_PATH" ] || continue
        CHECK_LINKS=1
        [ "$FILE_PATH" = "$AI_CONTEXT_FILE" ] && CHECK_LINKS=0
        if MARKDOWN_CHECK_LINKS="$CHECK_LINKS" python3 - "$FILE_PATH" <<'PY' >> "$MARKDOWN_VALIDATION_LOG" 2>&1
import os
import re
import sys
from pathlib import Path
from urllib.parse import unquote

path = Path(sys.argv[1])
text = path.read_bytes().decode('utf-8')
if '\ufffd' in text:
    raise SystemExit('replacement character found')
fence = None
prose_lines = []
for line in text.splitlines():
    marker = re.match(r"^ {0,3}(`{3,}|~{3,})(.*)$", line)
    if fence is None:
        if marker:
            fence = marker[1]
        else:
            prose_lines.append(line)
    elif marker and marker[1].startswith(fence) and not marker[2].strip():
        fence = None
if fence is not None:
    raise SystemExit('unbalanced fenced code block')
if os.environ.get('MARKDOWN_CHECK_LINKS', '1') == '1':
    prose = '\n'.join(prose_lines)
    prose = re.sub(r'(?ms)^<!-- AUTOMATION_PATCH_BEGIN -->[ \t]*$.*?^<!-- AUTOMATION_PATCH_END -->[ \t]*$', '', prose)
    prose = re.sub(r'(?ms)^<!-- AUTOMATION_REPLACE_BEGIN (UCDOK[0-9]{2}) -->[ \t]*$.*?^<!-- AUTOMATION_REPLACE_END \1 -->[ \t]*$', '', prose)
    for target in re.findall(r'\]\((?:<)?([^)>]+)', prose):
        target = unquote(target.split('#', 1)[0])
        if not target or target.startswith(('http://', 'https://', 'mailto:')):
            continue
        if not (path.parent / target).exists():
            raise SystemExit(f'broken local link: {target}')
print(f'PASS\t{path}\tUTF-8·코드블록·로컬 링크')
PY
        then
            continue
        fi
        return 1
    done
    return 0
}

update_history() {
    local NEXT_VERSION ENTRY_FILE TEMP_HISTORY RELATIVE_PROPOSAL RESULT_NOTE ERROR_NOTE
    [ "$HISTORY_UPDATED" = true ] && return 0
    [ -f "$HISTORY_FILE" ] || return 1
    NEXT_VERSION=$(awk '/버전 [0-9]+/ { value=$0; sub(/^[^0-9]*버전[[:space:]]*/, "", value); sub(/[^0-9].*$/, "", value); if (value+0 > max) max=value+0 } END { print max+1 }' "$HISTORY_FILE")
    RELATIVE_PROPOSAL="../reports/automation_$AUTOMATION_ID/고도화%20제안서.md"
    if [ -f "$RESULT_COPY" ]; then
        RESULT_NOTE="결과: $RESULT_COPY"
    else
        RESULT_NOTE='결과: XML 미생성'
    fi
    ERROR_NOTE="검증 상태: $CYCLE_STATUS"
    ENTRY_FILE=$(mktemp "$REFERENCE_DIR/.이력-항목.XXXXXX") || return 1
    {
        printf '\n- 버전 %s — 고도화 버전 `%s` (직전 적용 `%s`, 기준선 `%s`) · 모드 `%s`\n' "$NEXT_VERSION" "$AUTOMATION_RELEASE_VERSION" "$PREVIOUS_RELEASE_VERSION" "$BASELINE_RELEASE_VERSION" "$AUTOMATION_MODE"
        printf '  - 백업: `%s`\n' "${BUILD_BACKUP:-없음}"
        printf '  - %s\n' "$RESULT_NOTE"
        printf '  - %s\n' "$ERROR_NOTE"
        printf '  - [고도화 제안서](%s)\n' "$RELATIVE_PROPOSAL"
    } > "$ENTRY_FILE" || { rm -f -- "$ENTRY_FILE"; return 1; }
    TEMP_HISTORY=$(mktemp "$ROOT_DIR/자동화-수행이력.XXXXXX") || { rm -f -- "$ENTRY_FILE"; return 1; }
    if search_exact_line "### $DATE_HEADER" "$HISTORY_FILE"; then
        awk -v heading="### $DATE_HEADER" -v entry="$ENTRY_FILE" '
            { print }
            $0 == heading && inserted == 0 {
                while ((getline line < entry) > 0) print line
                close(entry)
                inserted=1
            }
            END { if (inserted == 0) exit 2 }
        ' "$HISTORY_FILE" > "$TEMP_HISTORY" || { rm -f -- "$TEMP_HISTORY" "$ENTRY_FILE"; return 1; }
    else
        {
            printf '### %s\n' "$DATE_HEADER"
            cat -- "$ENTRY_FILE"
            printf '\n'
            sed -n '1,$p' "$HISTORY_FILE"
        } > "$TEMP_HISTORY" || { rm -f -- "$TEMP_HISTORY" "$ENTRY_FILE"; return 1; }
    fi
    rm -f -- "$ENTRY_FILE"
    mv "$TEMP_HISTORY" "$HISTORY_FILE" || return 1
    HISTORY_UPDATED=true
    return 0
}

finish() {
    local RESULT_MESSAGE='XML 미생성'
    if [ -r "$AI_LOG" ]; then
        AI_LOG_TOKENS=$(awk '
            /^tokens used[[:space:]]*$/ {
                if (getline > 0 && $0 ~ /^[0-9,]+[[:space:]]*$/) {
                    gsub(/,/, ""); total += $0; found=1
                }
            }
            END { if (found) print total }
        ' "$AI_LOG")
    fi
    if write_proposal; then
        if [[ "$CYCLE_STATUS" == '제안 생성 · 승인 대기' && "$AI_VALIDATED" == true ]]; then
            python3 "$TOOL_DIR/docker_cycle_proposal.py" save "$PROPOSAL_FILE" "$AI_SOURCE_SHA" \
                "$SELECTED_CODES_CSV" "$AI_CHANGE_SCOPE" ||
                printf '[automation-warning] 승인 대기 후보 기록에 실패했습니다.\n' >&2
        fi
    else
        printf '[automation-warning] 고도화 제안서 작성에 실패했습니다.\n' >&2
    fi
    if ! validate_markdown_files; then
        printf '[automation-warning] Markdown UTF-8·코드블록·로컬 링크 검사가 실패했습니다. 로그=%s\n' "$MARKDOWN_VALIDATION_LOG" >&2
    fi
    if ! update_history; then
        printf '[automation-warning] 자동화 수행 이력 갱신에 실패했습니다. 제안서=%s\n' "$PROPOSAL_FILE" >&2
    fi
    if [ "$PATCH_APPLIED" = true ]; then
        python3 "$TOOL_DIR/record_docker_item_changes.py" "$ROOT_DIR" "${REPORT_DIR##*/}" \
            "$AUTOMATION_MODE" "$AUTOMATION_RELEASE_VERSION" "$CYCLE_STATUS" "${ITEM_HISTORY_SOURCES[@]}" ||
            printf '[automation-warning] 항목 수정기록 갱신에 실패했습니다.\n' >&2
    fi
    if ! python3 "$TOOL_DIR/archive_cycle_reports.py" --root "$ROOT_DIR" --keep 2 > "$REPORT_ARCHIVE_LOG" 2>&1; then
        printf '[automation-warning] 이전 자동화 보고서 이관에 실패했습니다. 로그=%s\n' "$REPORT_ARCHIVE_LOG" >&2
    fi
    printf '[automation] 상태=%s\n' "$CYCLE_STATUS"
    printf '[automation] proposal=%s\n' "$PROPOSAL_FILE"
    if [ -f "$SCRIPT_COPY" ]; then
        printf '[automation] script=%s\n' "$SCRIPT_COPY"
    fi
    if [ -f "$RESULT_COPY" ]; then
        RESULT_MESSAGE="$RESULT_COPY"
    fi
    printf '[automation] result=%s\n' "$RESULT_MESSAGE"
    if [ "$AI_ACTIVE" = true ] || [ -n "$AI_REUSED_CODES" ]; then
        printf '[automation] 소요시간=%ss · AI 실행=%ss · 호출=%s회\n' \
            "$((SECONDS - CYCLE_STARTED_SECONDS))" "$AI_ELAPSED_SECONDS" "$AI_CALL_COUNT"
        if [ -n "$AI_LOG_TOKENS" ]; then
            printf '[automation] AI 로그 토큰 합계=%s\n' "$AI_LOG_TOKENS"
        fi
    fi
}

fail() {
    FAILURE_REASON="$1"
    CYCLE_STATUS='실패'
    finish
    printf '[automation-error] %s\n' "$FAILURE_REASON" >&2
    exit 1
}

mkdir -p "$ROOT_DIR/reports" || exit 1
mkdir "$REPORT_DIR" || exit 1
mkdir -p "$AI_DIR" "$PATCH_DIR" "$LOG_DIR" || exit 1
for LOG_FILE in "$BUILD_LOG" "$BUILD_ERR" "$SYNTAX_LOG" "$MANIFEST_AUDIT_LOG" "$RUN_LOG" "$RUN_ERR" "$XML_VALIDATION_LOG" "$MARKDOWN_VALIDATION_LOG"; do
    : > "$LOG_FILE" || exit 1
done
command -v sha256sum >/dev/null 2>&1 || fail 'sha256sum 명령이 필요합니다.'
command -v grep >/dev/null 2>&1 || fail 'grep 또는 rg 명령이 필요합니다.'
command -v awk >/dev/null 2>&1 || fail 'awk 명령이 필요합니다.'
command -v python3 >/dev/null 2>&1 || fail 'python3 명령이 필요합니다.'
normalize_cycle_options
case "$AI_CHANGE_SCOPE" in full|xml-output) ;; *) fail 'AUTOMATION_CHANGE_SCOPE는 full 또는 xml-output이어야 합니다.' ;; esac
AI_SKIP_CALL=0
if [ -z "$AI_EVIDENCE_XML" ]; then
    AI_EVIDENCE_XML=$(find_latest_evidence_xml || true)
fi
if [[ "$AUTOMATION_MODE" == ai && "$AI_CHANGE_SCOPE" == full && "${AUTOMATION_INCREMENTAL:-1}" == 1 && -z "$INPUT_PROPOSAL_SOURCE" ]]; then
    if [ "$AI_FORCE_REVIEW" = 1 ]; then
        AI_FORCE_ITEMS="$SELECTED_CODES_CSV"
    elif [ -n "$AUTOMATION_ITEMS" ] && [ -z "$AI_FORCE_ITEMS" ]; then
        AI_FORCE_ITEMS="$SELECTED_CODES_CSV"
    fi
    AI_REVIEW_CODES=$(python3 "$TOOL_DIR/docker_ai_inputs.py" select "$ROOT_DIR" "$SELECTED_CODES_CSV" "$REPORT_DIR" "$AI_EVIDENCE_XML" "$AI_FORCE_ITEMS") ||
        fail 'SHA 기준 재사용 대상을 확인하지 못했습니다.'
    for CODE in ${SELECTED_CODES_CSV//,/ }; do
        case ",$AI_REVIEW_CODES," in
            *",$CODE,"*) ;;
            *) AI_REUSED_CODES="${AI_REUSED_CODES:+$AI_REUSED_CODES,}$CODE" ;;
        esac
    done
    {
        printf '요청 범위=%s\n' "$REQUESTED_CODES_CSV"
        printf 'AI 재검토=%s\n' "${AI_REVIEW_CODES:-없음}"
        printf '이전 검토 재사용=%s\n' "${AI_REUSED_CODES:-없음}"
        printf '사용 증거 XML=%s\n' "${AI_EVIDENCE_XML:-없음}"
    } > "$AI_REVIEW_LIST_FILE"
    if [ -z "$AI_REVIEW_CODES" ]; then
        AI_SKIP_CALL=1
        SELECTED_ITEM_COUNT=0
        PROPOSAL_STATUS='SHA가 일치한 항목별 검토 상태 재사용 · 패치 적용 0건'
    else
        SELECTED_CODES_CSV="$AI_REVIEW_CODES"
        SELECTED_ITEM_COUNT=$(awk -F, '{print NF}' <<< "$SELECTED_CODES_CSV")
    fi
fi
if [ -n "$INPUT_PROPOSAL_SOURCE" ]; then
    [ -r "$INPUT_PROPOSAL_SOURCE" ] || fail "입력 제안서를 읽을 수 없습니다: $INPUT_PROPOSAL_SOURCE"
    cp -- "$INPUT_PROPOSAL_SOURCE" "$INPUT_PROPOSAL_COPY" || fail '사용자 제출 원문을 보관할 수 없습니다.'
fi
if [[ "$AUTOMATION_MODE" == user && -s "$INPUT_PROPOSAL_COPY" ]]; then
    AI_SOURCE_SHA=$(sha256sum "$ROOT_DIR/collectors/docker/docker_items.sh" | awk '{print $1}')
    REUSE_STATUS=2
    if [[ "${AUTOMATION_APPLY_PROPOSAL:-0}" == 1 ]]; then
        REUSE_STATUS=0
        python3 "$TOOL_DIR/docker_cycle_proposal.py" reuse "$INPUT_PROPOSAL_SOURCE" "$AI_SOURCE_SHA" \
            "$SELECTED_CODES_CSV" "$AI_CHANGE_SCOPE" "$REPORT_DIR" > "$LOG_DIR/승인후보-검증.log" 2>&1 ||
            REUSE_STATUS=$?
        if [ "$REUSE_STATUS" -ne 0 ] && [ "$REUSE_STATUS" -ne 2 ]; then
            fail '승인 후보와 원본·범위 일치 여부를 확인하지 못했습니다. 적용 전 다시 검토가 필요합니다.'
        fi
    fi
    if [ "$REUSE_STATUS" -eq 0 ]; then
        APPROVED_PATCH_SHA=$(sha256sum "$PROPOSAL_PATCH_FILE" | awk '{print $1}')
        extract_proposal_patch "$AI_PROPOSAL_FILE" &&
            AI_PLAN_SUMMARY=$(validate_ai_patch_plan 2> "$LOG_DIR/AI-diff-검증.log") ||
            fail '승인 대기 후보의 재검증에 실패했습니다.'
        [ "$(sha256sum "$PROPOSAL_PATCH_FILE" | awk '{print $1}')" = "$APPROVED_PATCH_SHA" ] ||
            fail '재검증한 패치가 사용자에게 제시한 후보와 다릅니다.'
        AI_VALIDATED=true
        AI_REUSED_PROPOSAL=true
    elif ! search_exact_line '# 고도화 제안서' "$INPUT_PROPOSAL_COPY" && awk '
        $0 == "<!-- AUTOMATION_PATCH_BEGIN -->" { inside=1; next }
        $0 == "<!-- AUTOMATION_PATCH_END -->" { inside=0 }
        inside && /^--- a\// { found=1 }
        END { exit !found }
    ' "$INPUT_PROPOSAL_COPY"; then
        extract_proposal_patch "$INPUT_PROPOSAL_COPY" || fail '제출한 diff를 읽을 수 없습니다.'
    else
        AI_ACTIVE=true
    fi
fi
if [[ "$AUTOMATION_MODE" == ai-review || ( "$AUTOMATION_MODE" == ai && "$AI_SKIP_CALL" == 0 ) ]]; then
    AI_ACTIVE=true
fi
if [ "$AI_ACTIVE" = true ]; then
    AI_SOURCE_SHA=$(sha256sum "$ROOT_DIR/collectors/docker/docker_items.sh" | awk '{print $1}')
    write_ai_context
    run_ai_adapter
    prepare_ai_patch
fi
if [[ "$AUTOMATION_MODE" == ai-review || ( "$AUTOMATION_MODE" == user && "$AI_VALIDATED" == true && "${AUTOMATION_APPLY_PROPOSAL:-0}" != 1 ) ]]; then
    RUN_ITEM_COUNT=0
    PROPOSAL_STATUS='검토 완료 · 사용자 승인 대기'
    CYCLE_STATUS='제안 생성 · 승인 대기'
    finish
    exit 0
fi
if [ "$AUTOMATION_MODE" = ai ] && [ "$AI_VALIDATED" = true ]; then
    INPUT_PROPOSAL_FILE="$AI_PROPOSAL_FILE"
    AUTOMATION_APPLY_PROPOSAL=1
fi
if [[ "$AUTOMATION_MODE" == user || "$AUTOMATION_MODE" == ai ]]; then
    apply_input_proposal
fi

printf '[automation] 기준 변환·단일 파일 생성\n'
if ! bash "$TOOL_DIR/build_docker_script.sh" > "$BUILD_LOG" 2> "$BUILD_ERR"; then
    fail '기준 변환 또는 단일 스크립트 생성에 실패했습니다.'
fi
BUILD_BACKUP=$(awk -F= '$1 == "backup" { value=substr($0, index($0, "=") + 1) } END { print value }' "$BUILD_LOG")
: > "$SYNTAX_LOG"
for SCRIPT_FILE in \
    "$ROOT_DIR/docker_script_version_00.sh" \
    "$TOOL_DIR/build_docker_script.sh" \
    "$TOOL_DIR/convert_docker_reference_to_tsv.sh" \
    "$ROOT_DIR/collectors/docker/docker_env_common_v00.sh" \
    "$ROOT_DIR/collectors/docker/docker_runtime.sh" \
    "$ROOT_DIR/collectors/docker/docker_items.sh" \
    "$ROOT_DIR/collectors/docker/docker_guidance.sh"; do
    if bash -n "$SCRIPT_FILE" >> "$SYNTAX_LOG" 2>&1; then
        printf 'PASS\t%s\n' "$SCRIPT_FILE" >> "$SYNTAX_LOG"
    else
        fail "Bash 문법 검사 실패: $SCRIPT_FILE"
    fi
done

: > "$MANIFEST_AUDIT_LOG"
while IFS= read -r ITEM_CODE; do
    [ -n "$ITEM_CODE" ] || continue
    if search_quiet "^[[:space:]]*${ITEM_CODE}\(\)" "$ROOT_DIR/docker_script_version_00.sh"; then
        printf 'PASS\t%s\t함수 존재\n' "$ITEM_CODE" >> "$MANIFEST_AUDIT_LOG"
    else
        printf 'FAIL\t%s\t함수 누락\n' "$ITEM_CODE" >> "$MANIFEST_AUDIT_LOG"
        MISSING_CODES="$MISSING_CODES $ITEM_CODE"
    fi
done < <(printf '%s\n' ${SELECTED_CODES_CSV//,/ })
MISSING_CODES="${MISSING_CODES# }"
[ -z "$MISSING_CODES" ] || fail "기준 TSV와 실행 함수가 일치하지 않습니다: $MISSING_CODES"

TEST_DIR=$(mktemp -d /tmp/docker-upgrade-cycle.XXXXXX) || fail '테스트 디렉터리를 만들 수 없습니다.'
cp -p -- "$ROOT_DIR/docker_script_version_00.sh" "$TEST_DIR/docker_script_version_00.sh" || fail '실행본 스냅숏 생성에 실패했습니다.'
if (
    cd "$TEST_DIR" || exit 1
    DOCKER_EXECUTION_PROFILE=VM_GUEST DOCKER_AUDIT_ITEMS="$RUN_CODES_CSV" \
        bash "$TEST_DIR/docker_script_version_00.sh" > "$RUN_LOG" 2> "$RUN_ERR"
); then
    RUN_STATUS=0
else
    RUN_STATUS=$?
fi
[ "$RUN_STATUS" -eq 0 ] || fail "단일 스크립트 실행 실패: status=$RUN_STATUS"

RESULT_FILE=$(find "$TEST_DIR" -maxdepth 1 -type f -name 'Finance_Docker_*.xml' -print -quit)
[ -n "$RESULT_FILE" ] || fail 'XML 결과파일이 생성되지 않았습니다.'
if ! python3 "$TOOL_DIR/validate_docker_xml.py" "$RESULT_FILE" "$RUN_CODES_CSV" \
    --require-evidence --items-source "$ROOT_DIR/collectors/docker/docker_items.sh" > "$XML_VALIDATION_LOG" 2>&1; then
    cp -p -- "$RESULT_FILE" "$LOG_DIR/" || true
    fail 'XML 구조 검증에 실패했습니다.'
fi

if search_quiet '\[환경 시나리오\]|DIAGNOSTIC_REFERENCE' "$RESULT_FILE"; then
    fail '제거 대상 XML 문자열이 남아 있습니다.'
fi

cp -p -- "$TEST_DIR/docker_script_version_00.sh" "$SCRIPT_COPY" &&
    cp -p -- "$RESULT_FILE" "$REPORT_DIR/" || fail '실행본 또는 XML 보관에 실패했습니다.'
RESULT_COPY="$REPORT_DIR/${RESULT_FILE##*/}"
XML_VALIDATED=true
if ! python3 "$TOOL_DIR/docker_result_examples.py" record \
    "$ROOT_DIR/manifests/docker-result-examples.json" '자동화 실행' 'VM_GUEST' "$RESULT_COPY" ||
    ! bash "$TOOL_DIR/convert_docker_reference_to_tsv.sh" > "$LOG_DIR/판정사례-TSV.log" 2>&1; then
    printf '[automation-warning] XML 판정 사례를 갱신하지 못했습니다.\n' >&2
fi
CYCLE_STATUS='성공'
if [[ "$AUTOMATION_MODE" == ai && "$AI_CHANGE_SCOPE" == full && "$AI_SKIP_CALL" == 0 && -z "${AUTOMATION_PROPOSAL_FILE:-}" ]]; then
    python3 "$TOOL_DIR/docker_ai_inputs.py" record "$ROOT_DIR" "$SELECTED_CODES_CSV" "$AI_DIR" "$RESULT_COPY" ||
        printf '[automation-warning] SHA 검토 결과를 보관하지 못했습니다.\n' >&2
fi
finish
