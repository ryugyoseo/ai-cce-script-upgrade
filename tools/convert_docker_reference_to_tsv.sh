#!/usr/bin/env bash

set -u

TOOL_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(CDPATH= cd -- "$TOOL_DIR/.." && pwd)"
SOURCE_FILE="${1:-$ROOT_DIR/references/04. Docker_UCDOK01-32_상세진단기준.csv}"
OUTPUT_FILE="${2:-$ROOT_DIR/manifests/docker-ucdok.tsv}"
TEMP_FILE=""

fail() {
    printf '[tsv-error] %s\n' "$1" >&2
    exit 1
}

[ -r "$SOURCE_FILE" ] || fail "원본 기준 파일을 읽을 수 없습니다: $SOURCE_FILE"
mkdir -p "$(dirname -- "$OUTPUT_FILE")" || fail "TSV 출력 디렉터리를 만들 수 없습니다."
TEMP_FILE=$(mktemp "${OUTPUT_FILE}.tmp.XXXXXX") || fail 'TSV 임시 파일을 만들 수 없습니다.'
trap 'if [ -n "${TEMP_FILE:-}" ] && [ -e "$TEMP_FILE" ]; then rm -f "$TEMP_FILE"; fi' EXIT

if ! LC_ALL=C awk -F '\t' '
    BEGIN { OFS="\t"; valid=1 }
    {
        sub(/\r$/, "")
        if (NR == 1) width = NF
        if (NF != width || width < 14 || width > 16) {
            valid=0
        }
        print $0
    }
    END {
        if (NR < 3 || NR > 34 || valid != 1) {
            exit 1
        }
    }
' "$SOURCE_FILE" > "$TEMP_FILE"; then
    fail '기준 원본은 헤더 2행과 항목 1~32행의 탭 구분 형식이어야 하며, 모든 행의 열 수가 같아야 합니다(14~16열).'
fi

python3 "$TOOL_DIR/docker_result_examples.py" render "$ROOT_DIR/manifests/docker-result-examples.json" "$TEMP_FILE" ||
    fail 'XML 판정 사례 열 생성에 실패했습니다.'
mv "$TEMP_FILE" "$OUTPUT_FILE" || fail "TSV 설치에 실패했습니다: $OUTPUT_FILE"
TEMP_FILE=''
printf 'source=%s\noutput=%s\n' "$SOURCE_FILE" "$OUTPUT_FILE"
