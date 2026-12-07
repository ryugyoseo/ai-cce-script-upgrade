`collectors/docker/docker_items.sh` 파일에 전체 스크립트가 존재하며 아래와 같습니다.

프로젝트 사용자는 자체 보유한 스크립트가 있어야 현재 도구(프로젝트)를 사용 할 수 있습니다. 

## 2. 코드 구현 예시 (`UCDOK01`)

```bash
UCDOK01() {
    # daemon.json 점검 예시. 일반 파일, root:root, 허용 권한 0644를 기준으로 수집한 값과 비교한다.
    if [[ "$CUR_TYPE" != "$TYPE" \vert{}\vert{} "$CUR_UID" != 0 ||
          ( "$GROUP" = root && "$CUR_GID" != 0 ) ||
          ( "$GROUP" = docker && "$CUR_GROUP" != docker ) ]] ||
       (( (8#$CUR_MODE & ~8#$MODE) != 0 )); then
        BAD=$((BAD + 1))
        BAD_ROWS+=("$LABEL:$TARGET $CUR_OWNER:$CUR_GROUP/$CUR_MODE · 유형=$CUR_TYPE")
    else
        GOOD_ROWS+=("$LABEL: $TARGET$CUR_OWNER:$CUR_GROUP/$CUR_MODE")
    fi
}
