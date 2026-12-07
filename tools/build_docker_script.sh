#!/usr/bin/env bash

set -u

BUILD_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(CDPATH= cd -- "$BUILD_DIR/.." && pwd)"
RUNTIME_FILE="$ROOT_DIR/collectors/docker/docker_runtime.sh"
ENV_FILE="$ROOT_DIR/collectors/docker/docker_env_common_v00.sh"
ITEMS_FILE="$ROOT_DIR/collectors/docker/docker_items.sh"
GUIDANCE_FILE="$ROOT_DIR/collectors/docker/docker_guidance.sh"
REFERENCE_FILE="$ROOT_DIR/references/04. Docker_UCDOK01-32_상세진단기준.csv"
MANIFEST_FILE="$ROOT_DIR/manifests/docker-ucdok.tsv"
CONVERTER_FILE="$ROOT_DIR/tools/convert_docker_reference_to_tsv.sh"
OUTPUT_FILE="$ROOT_DIR/docker_script_version_00.sh"
TEMP_OUTPUT=""
RELEASE_VERSION="${AUTOMATION_RELEASE_VERSION:-2.1}"
PREVIOUS_RELEASE_VERSION='2.0'
BASELINE_VERSION='1.5'

fail() {
    printf '[build-error] %s\n' "$1" >&2
    exit 1
}

for REQUIRED_FILE in "$RUNTIME_FILE" "$ENV_FILE" "$ITEMS_FILE" "$GUIDANCE_FILE" "$REFERENCE_FILE" "$CONVERTER_FILE"; do
    [ -r "$REQUIRED_FILE" ] || fail "필수 입력 파일을 읽을 수 없습니다: $REQUIRED_FILE"
done

for DIRECT_XML in "$ROOT_DIR"/Finance_Docker_*.xml; do
    [ -f "$DIRECT_XML" ] || continue
    [ "${DIRECT_XML##*/}" != 'Finance_Docker_hostname_ip_date.xml' ] || continue
    python3 "$BUILD_DIR/docker_result_examples.py" record \
        "$ROOT_DIR/manifests/docker-result-examples.json" 'VM 직접 실행' 'Docker' "$DIRECT_XML" ||
        printf '[build-warning] 직접 실행 XML 사례를 읽지 못했습니다: %s\n' "${DIRECT_XML##*/}" >&2
done
bash "$CONVERTER_FILE" "$REFERENCE_FILE" "$MANIFEST_FILE" >/dev/null || fail '기준 원본의 TSV 변환에 실패했습니다.'
ITEM_MAP=$(awk -F '\t' '
    NR > 2 {
        if ($3 !~ /^[0-9]+$/ || $3 < 1 || $3 > 32 || $3 <= previous ||
            $4 != sprintf("UCDOK%02d", $3) ||
            $5 !~ /^PRCC-[0-9][0-9][0-9]$/ || seen[$5]++) invalid=1
        else printf "  \047%s:%s\047\n", $4, $5
        previous=$3 + 0
    }
    END { if (NR < 3 || invalid) exit 1 }
' "$MANIFEST_FILE") || fail 'TSV의 UCDOK·PRCC 매핑이나 항목 순서가 올바르지 않습니다.'

TEMP_OUTPUT=$(mktemp "$ROOT_DIR/docker_script_version_00.sh.build.XXXXXX") || fail '임시 출력 파일을 만들 수 없습니다.'
trap 'if [ -n "${TEMP_OUTPUT:-}" ] && [ -e "$TEMP_OUTPUT" ]; then rm -f "$TEMP_OUTPUT"; fi' EXIT

{
    printf '%s\n' '#!/usr/bin/env bash'
    printf '%s\n' '# Docker 점검 단일 실행 파일. 개발 소스: collectors/docker, references, manifests.'
    printf '# 고도화 버전: %s; 직전 적용 버전: %s; 기존 기준선 버전: %s\n' "$RELEASE_VERSION" "$PREVIOUS_RELEASE_VERSION" "$BASELINE_VERSION"
    sed -n '2,$p' "$ENV_FILE"
    awk '
        NR <= 3 { next }
        $0 == "# <DOCKER_MODULES>" { exit }
        { print }
    ' "$RUNTIME_FILE"
    sed -n '1,$p' "$ITEMS_FILE"
    sed -n '1,$p' "$GUIDANCE_FILE"
    printf 'DOCKER_ITEM_MAP=(\n%s\n)\n' "$ITEM_MAP"
    awk '
        BEGIN { started=0 }
        $0 == "# </DOCKER_MODULES>" { started=1; next }
        started { print }
    ' "$RUNTIME_FILE"
} > "$TEMP_OUTPUT" || fail '단일 스크립트 조합에 실패했습니다.'

if [ -f "$OUTPUT_FILE" ]; then
    mkdir -p -- "$ROOT_DIR/backup" || fail '백업 디렉터리를 만들 수 없습니다.'
    STAMP=$(date +%Y%m%d_%H%M)
    BACKUP_FILE="$ROOT_DIR/backup/docker_script_version_00.sh_${STAMP}_bak"
    if [ -e "$BACKUP_FILE" ]; then
        BACKUP_FILE="$ROOT_DIR/backup/docker_script_version_00.sh_${STAMP}_$(date +%S)_bak"
    fi
    cp -p "$OUTPUT_FILE" "$BACKUP_FILE" || fail "기존 스크립트 백업에 실패했습니다: $BACKUP_FILE"
    printf 'backup=%s\n' "$BACKUP_FILE"
fi

mv "$TEMP_OUTPUT" "$OUTPUT_FILE" || fail '단일 스크립트 설치에 실패했습니다.'
TEMP_OUTPUT=''
chmod 755 "$OUTPUT_FILE" || fail '단일 스크립트 실행 권한 설정에 실패했습니다.'
printf 'output=%s\n' "$OUTPUT_FILE"
