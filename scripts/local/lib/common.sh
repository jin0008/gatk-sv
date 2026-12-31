# shellcheck shell=bash
# Shared setup; source this from the numbered scripts.
set -Eeuo pipefail

LOCAL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_DIR="$(cd "${LOCAL_DIR}/../.." && pwd)"

log() { echo "[$(date +'%F %T')] $*" >&2; }
die() { log "ERROR: $*"; exit 1; }

CONFIG="${GATKSV_CONFIG:-${LOCAL_DIR}/config.sh}"
[[ -f "${CONFIG}" ]] || die "No config at ${CONFIG}. Copy config.example.sh to config.sh and edit it."
# shellcheck source=/dev/null
source "${CONFIG}"

for v in WORK_DIR REF_DIR; do
  [[ "${!v:-}" == /* ]] || die "${v} must be an absolute path in ${CONFIG}"
done

export WORK_DIR REF_DIR COHORT_NAME="${COHORT_NAME:-cohort}"
export VENV_DIR="${WORK_DIR}/venv"
export MINIWDL_CFG="${WORK_DIR}/miniwdl.cfg"
export RESOURCES_JSON="${REF_DIR}/resources.local.json"
export DOCKERS_JSON="${WORK_DIR}/dockers.local.json"
export MANIFEST="${WORK_DIR}/manifest.tsv"
export LINKS_DIR="${WORK_DIR}/links"
export EVIDENCE_DIR="${WORK_DIR}/evidence"
export RUNS_DIR="${WORK_DIR}/runs"

need() { command -v "$1" >/dev/null || die "'$1' is not installed"; }
free_gb() { df -BG --output=avail "$1" | tail -1 | tr -dc '0-9'; }

run_module() { "${VENV_DIR}/bin/python" "${LOCAL_DIR}/lib/run_module.py" "$@"; }

# Runs a module once per batch, one batch after another. Extra arguments go to run_module.py.
run_batches() {
  local batch batches
  [[ -f "${WORK_DIR}/state/batches.json" ]] || die "No batches yet. Run 04_train_gcnv.sh first."
  mapfile -t batches < <(jq -r 'keys_unsorted[]' "${WORK_DIR}/state/batches.json")
  for batch in "${batches[@]}"; do run_module "$1" --batch "${batch}" "${@:2}"; done
}

# Only one numbered script may change the results at a time.
lock_steps() {
  mkdir -p "${WORK_DIR}/state"
  exec 8>"${WORK_DIR}/state/lock"
  flock -n 8 || die "Another step from 04 on is still running"
}
