UCDOK01() {
    # daemon.json 점검 예시. 일반 파일, root:root, 허용 권한 0644를 기준으로 수집한 값과 비교한다.
    if [[ "$CUR_TYPE" != "$TYPE" || "$CUR_UID" != 0 ||
          ( "$GROUP" = root && "$CUR_GID" != 0 ) ||
          ( "$GROUP" = docker && "$CUR_GROUP" != docker ) ]] ||
       (( (8#$CUR_MODE & ~8#$MODE) != 0 )); then
        BAD=$((BAD + 1))
        BAD_ROWS+=("$LABEL: $TARGET $CUR_OWNER:$CUR_GROUP/$CUR_MODE · 유형=$CUR_TYPE")
    else
        GOOD_ROWS+=("$LABEL: $TARGET $CUR_OWNER:$CUR_GROUP/$CUR_MODE")
    fi
}
