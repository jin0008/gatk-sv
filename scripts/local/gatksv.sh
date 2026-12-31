#!/bin/bash
# Runs the numbered steps one at a time or as a range, and shows how far the analysis is.
# Usage:
#   bash gatksv.sh                     진행 상황과 다음에 실행할 명령
#   bash gatksv.sh 05                  05 단계만 실행
#   bash gatksv.sh 09 10000 S1 S2      한 단계에 옵션 전달
#   bash gatksv.sh 05-08               05부터 08까지 차례로 실행, 오류가 나면 멈춤
#   bash gatksv.sh --bg 05-08          터미널을 닫아도 계속 실행
#   bash gatksv.sh log                 가장 최근 로그 따라 보기 (Ctrl+C로 나가도 실행은 계속됨)
[[ "${1:-}" == -h || "${1:-}" == --help ]] && { sed -n '3,9s/^# \{0,1\}//p' "$0"; exit 0; }
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

STEPS=(00 01 02 03 04 05 06 07 08 09 10 11 12 13)
declare -A TITLE=(
  [00]="설치와 리소스 준비" [01]="샘플 찾기와 검사" [02]="샘플별 증거 수집" [03]="샘플 QC"
  [04]="샘플 확정, gCNV 학습" [05]="증거 병합" [06]="SV 묶기" [07]="근거 검정" [08]="약한 후보 제거"
  [09]="이상 샘플 제거" [10]="유전자형 판정" [11]="전체 VCF 만들기" [12]="정제와 필터링" [13]="주석 달기")
# Modules of each step; those with "@" run once per batch.
declare -A MODULES=(
  [04]="@TrainGCNV" [05]="@GatherBatchEvidence" [06]="@ClusterBatch" [07]="@GenerateBatchMetrics"
  [08]="@FilterBatchSites" [09]="@FilterBatchSamples" [10]="MergeBatchSites @GenotypeBatch RegenotypeCNVs"
  [11]="CombineBatches ResolveComplexVariants GenotypeComplexVariants CleanVcf"
  [12]="RefineComplexVariants JoinRawCalls SVConcordance ScoreGenotypes FilterGenotypes"
  [13]="@CallGenomicDisorderCNVs IntegrateGDVcf AnnotateVcf")
# A range stops after these steps, because someone has to look at the result first.
declare -A CHECK=(
  [03]="${WORK_DIR}/qc/의 sample_review.tsv와 cohort.ped를 확인하고 고치세요."
  [08]="샘플별 SV 개수 그림을 보고 09에서 뺄 샘플을 정하세요. 예: bash gatksv.sh 09 10000 샘플1 샘플2")
LOG_DIR="${WORK_DIR}/logs"

usable_samples() { awk -F'\t' 'NR>1 && ($3=="OK" || $3=="WARN") {print $1}' "${MANIFEST}"; }

# Sets STATE (complete, partial, todo), DETAIL, and NEWEST (time of the newest result, 0 if none).
check_step() {
  local step="$1" id module name path total=0 finished=0 units
  STATE=todo DETAIL="" NEWEST=0
  case "${step}" in
    00)
      if [[ -f "${RESOURCES_JSON}" && -f "${DOCKERS_JSON}" && -f "${MINIWDL_CFG}" && -x "${VENV_DIR}/bin/python" ]]; then
        STATE=complete
      fi ;;
    01)
      if [[ -f "${MANIFEST}" ]]; then STATE=complete DETAIL="사용할 샘플 $(usable_samples | wc -l)명"; fi ;;
    02)
      [[ -f "${MANIFEST}" ]] || return 0
      while read -r id; do
        total=$((total + 1))
        if [[ -f "${EVIDENCE_DIR}/${id}/outputs.json" ]]; then finished=$((finished + 1)); fi
      done < <(usable_samples)
      DETAIL="${finished}/${total}명"
      if ((total > 0 && finished == total)); then STATE=complete; elif ((finished > 0)); then STATE=partial; fi ;;
    03)
      if [[ -f "${WORK_DIR}/qc/sample_review.tsv" ]]; then STATE=complete; fi ;;
    *)
      for module in ${MODULES[${step}]}; do
        name="${module#@}"
        if [[ "${module}" == @* ]]; then units=("${BATCHES[@]}"); else units=("${COHORT_NAME}"); fi
        ((${#units[@]} > 0)) || total=$((total + 1))
        for id in "${units[@]}"; do
          total=$((total + 1))
          path="${RUNS_DIR}/${name}/${id}/result.json"
          if [[ -f "${path}" ]]; then
            finished=$((finished + 1))
            if (($(stat -c %Y "${path}") > NEWEST)); then NEWEST=$(stat -c %Y "${path}"); fi
          fi
        done
      done
      if ((finished == total)); then
        STATE=complete DETAIL="$(date -d "@${NEWEST}" +'%F %H:%M')"
      elif ((finished > 0)); then
        STATE=partial DETAIL="모듈 ${finished}/${total}개"
      fi ;;
  esac
}

load_batches() {
  BATCHES=()
  if [[ -f "${WORK_DIR}/state/batches.json" ]]; then
    mapfile -t BATCHES < <(jq -r 'keys_unsorted[]' "${WORK_DIR}/state/batches.json")
  fi
}

running_pid() {
  local pid
  [[ -f "${LOG_DIR}/running" ]] || return 1
  pid=$(<"${LOG_DIR}/running")
  if [[ -n "${pid}" ]] && grep -qs gatksv.sh "/proc/${pid}/cmdline"; then echo "${pid}"; else return 1; fi
}

excluded_samples() {
  local batch path
  for batch in "${BATCHES[@]}"; do
    path="${RUNS_DIR}/FilterBatchSamples/${batch}/inputs.json"
    if [[ -f "${path}" ]]; then jq -r '."FilterBatchSamples.exclude_samples" // [] | .[]' "${path}"; fi
  done | paste -sd' '
}

show_status() {
  local step mark next="" previous=0 pid final
  load_batches
  echo "작업 폴더: ${WORK_DIR}"
  for step in "${STEPS[@]}"; do
    check_step "${step}"
    case "${STATE}" in complete) mark="[완료]" ;; partial) mark="[일부]" ;; *) mark="[    ]" ;; esac
    if [[ "${STATE}" == complete ]] && ((NEWEST > 0 && NEWEST < previous)); then
      mark="[다시]" STATE=stale DETAIL="앞 단계가 더 나중에 실행됨"
    fi
    if ((NEWEST > previous)); then previous=${NEWEST}; fi
    if [[ "${STATE}" != complete && -z "${next}" ]]; then next="${step}"; fi
    echo "${mark} ${step} ${TITLE[${step}]}${DETAIL:+  (${DETAIL})}"
  done
  echo
  if pid=$(running_pid); then
    echo "지금 실행 중입니다 (PID ${pid}). 로그 보기: bash gatksv.sh log"
  elif [[ -n "${next}" ]]; then
    if [[ "${next}" == 04 ]]; then echo "먼저 확인: ${CHECK[03]}"; fi
    if [[ "${next}" == 09 ]]; then echo "먼저 확인: ${CHECK[08]}"; fi
    echo "다음 명령: bash gatksv.sh ${next}"
  else
    final=$(jq -r '.annotated_vcf // empty' "${WORK_DIR}/state/cohort.json")
    echo "모든 단계가 끝났습니다. 최종 VCF: ${final}"
  fi
}

# Step 09 keeps every sample unless told otherwise, so never repeat it by accident without its options.
guard_09() {
  local excluded
  load_batches
  check_step 09
  [[ "${STATE}" == complete ]] || return 0
  excluded=$(excluded_samples)
  die "09는 이미 끝났습니다 (이름으로 뺀 샘플: ${excluded:-없음}). 다시 하려면 옵션을 모두 적으세요. 예: bash gatksv.sh 09 10000 ${excluded}"
}

run_steps() {
  local first="$1" last="$2" step script newest_08
  shift 2
  for step in "${STEPS[@]}"; do
    [[ "${step}" < "${first}" || "${step}" > "${last}" ]] && continue
    if [[ "${step}" == 09 && "${first}" != "${last}" ]]; then
      load_batches
      check_step 08
      newest_08=${NEWEST}
      check_step 09
      if [[ "${STATE}" == complete ]]; then
        ((NEWEST >= newest_08)) || guard_09
        log "09는 이미 끝나 건너뜁니다 (이름으로 뺀 샘플: $(excluded_samples))"
        continue
      fi
    fi
    script=("${LOCAL_DIR}/${step}"_*.sh)
    log "===== ${step} ${TITLE[${step}]} 시작 ====="
    bash "${script[0]}" "$@" || die "${step} 단계에서 멈췄습니다. 고친 뒤 같은 명령을 다시 실행하면 이어서 진행합니다."
    log "===== ${step} ${TITLE[${step}]} 끝 ====="
    if [[ -n "${CHECK[${step}]:-}" ]]; then
      log "확인할 것: ${CHECK[${step}]}"
      if [[ "${step}" < "${last}" ]]; then log "확인이 필요해 여기서 멈춥니다."; break; fi
    fi
  done
}

background=0
if [[ "${1:-}" == --bg ]]; then background=1; shift; fi

case "${1:-status}" in
  status) show_status; exit 0 ;;
  log)
    latest=$(find "${LOG_DIR}" -name '*.log' -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -1 | cut -d' ' -f2-)
    [[ -n "${latest}" ]] || die "아직 로그가 없습니다."
    echo "${latest}"
    exec tail -n 40 -f "${latest}" ;;
esac

range="$1"
shift
[[ "${range}" =~ ^([0-9]{1,2})(-([0-9]{1,2}))?$ ]] || die "단계는 05 또는 05-08처럼 적으세요. 도움말: bash gatksv.sh --help"
first=$(printf '%02d' "$((10#${BASH_REMATCH[1]}))")
last=$(printf '%02d' "$((10#${BASH_REMATCH[3]:-${BASH_REMATCH[1]}}))")
[[ -n "${TITLE[${first}]:-}" && -n "${TITLE[${last}]:-}" ]] || die "00부터 13까지만 있습니다."
[[ ! "${first}" > "${last}" ]] || die "앞 단계 번호가 더 큽니다: ${range}"
if [[ "${first}" != "${last}" && $# -gt 0 ]]; then die "옵션은 한 단계만 실행할 때 쓸 수 있습니다."; fi
if pid=$(running_pid); then die "이미 실행 중입니다 (PID ${pid}). 로그 보기: bash gatksv.sh log"; fi
if [[ "${first}" == 09 && "${last}" == 09 && $# -eq 0 ]]; then guard_09; fi

mkdir -p "${LOG_DIR}"
log_file="${LOG_DIR}/$(date +%Y%m%d_%H%M%S)_${first}-${last}.log"
if ((background)); then
  setsid nohup bash "${LOCAL_DIR}/gatksv.sh" "${range}" "$@" >/dev/null 2>&1 </dev/null &
  sleep 1
  echo "뒤에서 실행을 시작했습니다. 진행 상황: bash gatksv.sh, 로그: bash gatksv.sh log"
  exit 0
fi
echo $$ > "${LOG_DIR}/running"
trap 'rm -f "${LOG_DIR}/running"' EXIT
run_steps "${first}" "${last}" "$@" 2>&1 | tee "${log_file}"
