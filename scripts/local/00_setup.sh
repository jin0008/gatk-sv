#!/bin/bash
# Installs miniwdl, downloads hg38 resources, pulls docker images, and runs a small test.
# Safe to re-run: finished downloads are skipped.
# Usage: bash 00_setup.sh [--skip-images] [--skip-resources]
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

images=1 resources=1
for a in "$@"; do
  case "$a" in
    --skip-images) images=0 ;;
    --skip-resources) resources=0 ;;
    *) die "Unknown option: $a" ;;
  esac
done

for c in docker jq curl python3 openssl flock; do need "$c"; done
docker info >/dev/null 2>&1 || die "Cannot use docker. Start it, or add yourself to the docker group and log in again."
mkdir -p "${WORK_DIR}" "${REF_DIR}" "${LINKS_DIR}" "${EVIDENCE_DIR}" "${RUNS_DIR}"

log "Free space: WORK_DIR $(free_gb "${WORK_DIR}") GB, docker $(free_gb "$(docker info -f '{{.DockerRootDir}}')" 2>/dev/null || echo '?') GB"

# ---- miniwdl ----
[[ -x "${VENV_DIR}/bin/python" ]] || python3 -m venv "${VENV_DIR}" || die "python3-venv is missing"
"${VENV_DIR}/bin/pip" install -q --disable-pip-version-check 'miniwdl==1.16.0' 'pysam>=0.22,<1'

# allow_any_input: let WDLs find an index by adding ".tbi" to a file name (see lib/miniwdl_run.py).
# mount_tmpdir: keep task scratch in WORK_DIR rather than on the system disk.
# copy_input_files_for: these tasks unpack, move, delete, hard-link or index their input files, so they need their own copy.
# delete_work + output_hardlinks: drop large temporary files (e.g. Wham's BAM) when a task succeeds.
cat > "${MINIWDL_CFG}" <<CFG
[scheduler]
fail_fast = false
[file_io]
output_hardlinks = true
delete_work = success
mount_tmpdir = true
allow_any_input = true
copy_input_files_for = ["FilterIntervals", "DetermineGermlineContigPloidyCohortMode", "GermlineCNVCallerCohortMode", "DetermineGermlineContigPloidyCaseMode", "GermlineCNVCallerCaseMode", "BundlePostprocessingInvariants", "ResolveManta", "TarFiles", "GetVcfSize", "BundledPostprocessGermlineCNVCalls", "PostprocessGermlineCNVCalls", "GcnvVcfToBed", "MergeEvidence", "SDtoBAF", "MakeRawCombinedBed", "GetRegenotype", "RestoreUnresolvedCnv", "SplitBedBySize", "RdTestGenotype", "CleanVcfPostprocess", "StitchFragmentedCnvs", "SplitUncompressed", "SplitVcf", "SVAnnotate", "PlotQcPerFamily"]
[call_cache]
put = true
get = true
dir = ${WORK_DIR}/cache
CFG

# ---- hg38 resources ----
fetch() {
  local url="https://storage.googleapis.com/${1#gs://}" dest="${REF_DIR}/${1#gs://}"
  local headers size md5
  headers=$(curl -fsSI --retry 5 "${url}" | tr -d '\r') || { echo "FAILED ${1}" >&2; return 1; }
  size=$(awk 'tolower($1)=="content-length:"{print $2}' <<<"${headers}")
  [[ -f "${dest}" && $(stat -c %s "${dest}") == "${size}" ]] && return 0
  mkdir -p "$(dirname "${dest}")"
  # An empty object cannot be resumed with a byte range.
  if [[ "${size}" == 0 ]]; then : > "${dest}"; return 0; fi
  if [[ ! -f "${dest}.part" || $(stat -c %s "${dest}.part") != "${size}" ]]; then
    curl -fsS --retry 5 -C - -o "${dest}.part" "${url}" || { echo "FAILED ${1}" >&2; return 1; }
  fi
  md5=$(sed -n 's/^x-goog-hash:.*md5=//Ip' <<<"${headers}" | head -1)
  if [[ $(stat -c %s "${dest}.part") != "${size}" ]] ||
     { [[ -n "${md5}" ]] && [[ $(openssl md5 -binary "${dest}.part" | base64) != "${md5}" ]]; }; then
    rm -f "${dest}.part"; echo "FAILED (corrupt, re-run to retry) ${1}" >&2; return 1
  fi
  mv "${dest}.part" "${dest}"
  echo "  $(basename "${dest}")" >&2
}
export -f fetch


if ((resources)); then
  log "Downloading hg38 resources to ${REF_DIR}"
  # Benchmarking sets are optional plots and partly private, so they are left out.
  selected=$(jq 'with_entries(select(.key | test("benchmarking|hgsv_|hgdp") | not))' \
    "${REPO_DIR}/inputs/values/resources_hg38.json")
  jq -r '.. | strings | select(startswith("gs://"))' <<<"${selected}" | sort -u |
    xargs -P 4 -I{} bash -c 'fetch "$1"' _ {} || die "Some downloads failed; re-run this script."
  jq --arg ref "${REF_DIR}/" \
    'walk(if type == "string" and startswith("gs://") then $ref + ltrimstr("gs://") else . end)' \
    <<<"${selected}" > "${RESOURCES_JSON}"
fi

# ---- docker images ----
# The original linux_docker needs a Google login. It is plain Ubuntu 18.04, used only for basic shell tasks.
jq '.linux_docker = "ubuntu:18.04"' "${REPO_DIR}/inputs/values/dockers.json" > "${DOCKERS_JSON}"
if ((images)); then
  log "Pulling docker images"
  failed=0
  while read -r image; do
    log "  ${image}"
    docker pull -q "${image}" >/dev/null || failed=$((failed + 1))
  done < <(jq -r '.gatk_docker, .gq_recalibrator_docker, .manta_docker, .wham_docker, .scramble_docker,
         .samtools_cloud_docker, .sv_base_docker, .sv_base_mini_docker, .sv_pipeline_docker,
         .cnmops_docker, .linux_docker' "${DOCKERS_JSON}" | sort -u)
  ((failed == 0)) || die "${failed} images could not be pulled; see the messages above and re-run."
fi

# ---- end-to-end check of miniwdl + docker (also initialises docker swarm) ----
log "Running a small miniwdl test"
image=$(jq -r .sv_base_mini_docker "${DOCKERS_JSON}")
"${VENV_DIR}/bin/miniwdl" run "${LOCAL_DIR}/lib/selftest.wdl" "image=${image}" --no-cache \
  -d "${RUNS_DIR}/selftest" -o "${WORK_DIR}/selftest.json" ||
  die "miniwdl test failed; see ${RUNS_DIR}/selftest"
log "Setup finished. Next: bash 01_manifest.sh"
