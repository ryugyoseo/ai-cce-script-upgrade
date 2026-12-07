#!/usr/bin/env bash
set -eu

TOOL_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
MANIFEST_FILE="$TOOL_DIR/../manifests/docker-ucdok.tsv"
batch_size="${AUTOMATION_BATCH_SIZE:-4}"
[[ "$batch_size" =~ ^([1-9]|[12][0-9]|3[0-2])$ ]] || {
    printf '%s\n' 'AUTOMATION_BATCH_SIZE는 1~32여야 합니다.' >&2
    exit 2
}

requested="${AUTOMATION_ITEMS:-}"
declare -a ordered=()
declare -A chosen=()
available_codes=$(awk -F '\t' 'NR > 2 && $4 ~ /^UCDOK[0-9][0-9]$/ { print $4 }' "$MANIFEST_FILE")
mapfile -t available <<< "$available_codes"
if [ -n "$requested" ]; then
    IFS=, read -r -a raw_codes <<< "$requested"
    for raw_code in "${raw_codes[@]}"; do
        number="${raw_code#UCDOK}"
        [[ "$number" =~ ^[0-9]{1,2}$ ]] && ((10#$number >= 1 && 10#$number <= 32)) || {
            printf '잘못된 진단 항목: %s\n' "$raw_code" >&2
            exit 2
        }
        printf -v code 'UCDOK%02d' "$((10#$number))"
        if ! grep -Fxq -- "$code" <<< "$available_codes"; then
            printf '기준 TSV에 없는 항목입니다: %s\n' "$code" >&2
            exit 2
        fi
        chosen["$code"]=1
    done
fi

for code in "${available[@]}"; do
    [ -n "$code" ] || continue
    if [[ -z "$requested" || -n "${chosen[$code]:-}" ]]; then
        ordered+=("$code")
    fi
done
(("${#ordered[@]}" > 0)) || exit 2

previous_start=''
for ((offset=0; offset<${#ordered[@]}; offset+=batch_size)); do
    current_start=$(date +%s)
    if [ "$current_start" = "$previous_start" ]; then
        sleep 1
    fi
    previous_start=$(date +%s)
    batch=$(IFS=,; printf '%s' "${ordered[*]:offset:batch_size}")
    printf '[automation] 묶음 시작=%s\n' "$batch"
    if ! AUTOMATION_MODE=ai AUTOMATION_OUTPUT_SCOPE=selected AUTOMATION_ITEMS="$batch" \
        bash "$TOOL_DIR/run_docker_upgrade_cycle.sh"; then
        printf '[automation-error] 실패 묶음=%s · 이 범위부터 다시 실행하십시오.\n' "$batch" >&2
        exit 1
    fi
done
