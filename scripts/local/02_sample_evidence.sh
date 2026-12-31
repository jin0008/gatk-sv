#!/bin/bash
# Runs GatherSampleEvidence (Manta, Wham, Scramble, read depth, PE/SR/SD) for each sample.
# Finished samples are skipped, and a failed sample resumes from its last finished task.
# Usage: bash 02_sample_evidence.sh [--limit N] [--sample ID] [--jobs N] [--status]
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

limit=0 only="" status=0
while (($#)); do
  case "$1" in
    --limit) limit="${2:?}"; shift 2 ;;
    --sample) only="${2:?}"; shift 2 ;;
    --jobs) JOBS="${2:?}"; shift 2 ;;
    --status) status=1; shift ;;
    *) die "Unknown option: $1" ;;
  esac
done
[[ -f "${MANIFEST}" ]] || die "Run 01_manifest.sh first"

TIMING="${WORK_DIR}/timing.tsv"
FAILED="${WORK_DIR}/failed_samples.txt"
STAGING_DIR="${WORK_DIR}/staging"
export TIMING FAILED MIN_FREE_GB REPO_DIR STAGING_DIR
# Arrays cannot be exported, so pass the folders one per line.
declare -p COPY_FIRST &>/dev/null || COPY_FIRST=()
COPY_FIRST_LINES=$(printf '%s\n' "${COPY_FIRST[@]}")
export COPY_FIRST_LINES

usable() { awk -F'\t' 'NR>1 && ($3=="OK" || $3=="WARN") {print $1}' "${MANIFEST}"; }

if ((status)); then
  total=0 finished=0
  while read -r id; do
    total=$((total + 1))
    if [[ -f "${EVIDENCE_DIR}/${id}/outputs.json" ]]; then finished=$((finished + 1)); else echo "pending ${id}"; fi
  done < <(usable)
  echo "${finished} of ${total} finished"
  exit 0
fi

mkdir -p "${EVIDENCE_DIR}" "${RUNS_DIR}"
exec 9>"${WORK_DIR}/02.lock"
flock -n 9 || die "02_sample_evidence.sh is already running"
[[ "$(docker info -f '{{.Swarm.LocalNodeState}}' 2>/dev/null)" == active ]] ||
  die "Docker is not ready. Run 00_setup.sh first."

# True if a file is in one of the COPY_FIRST folders (network drives).
is_remote() {
  local root
  while read -r root; do
    if [[ -n "${root}" && "$1" == "${root%/}"/* ]]; then return 0; fi
  done <<<"${COPY_FIRST_LINES}"
  return 1
}

# Copies the reads and index into WORK_DIR/staging. A complete copy from an earlier try is reused, and
# the timestamps are kept, so that finished tasks of a failed sample are still found in the call cache.
stage() {
  local link=$1 suffix file copy
  mkdir -p "${STAGING_DIR}"
  case "${link}" in *.bam) suffix=.bai ;; *) suffix=.crai ;; esac
  for file in "${link}" "${link}${suffix}"; do
    copy="${STAGING_DIR}/$(basename "${file}")"
    if [[ -f "${copy}" && "$(stat -c '%s %Y' "${copy}")" == "$(stat -Lc '%s %Y' "${file}")" ]]; then continue; fi
    cp -L --preserve=timestamps "${file}" "${copy}.tmp" || return 1
    [[ "$(stat -c %s "${copy}.tmp")" == "$(stat -Lc %s "${file}")" ]] || return 1
    mv "${copy}.tmp" "${copy}" || return 1
  done
}

run_sample() {
  local id=$1 link=$2 aligner=$3
  local dir="${RUNS_DIR}/${id}" start=${SECONDS} avail
  avail=$(df -BG --output=avail "${WORK_DIR}" | tail -1 | tr -dc '0-9')
  if ((avail < MIN_FREE_GB)); then
    echo "[$(date +'%F %T')] ${id}: not started, only ${avail} GB free in WORK_DIR" >&2
    echo "${id}" >> "${FAILED}"; return 0
  fi
  mkdir -p "${dir}"
  if is_remote "$(readlink "${link}")"; then
    echo "[$(date +'%F %T')] ${id}: copying to ${STAGING_DIR}" >&2
    if ! stage "${link}"; then
      echo "[$(date +'%F %T')] ${id}: FAILED, could not copy the reads" >&2
      echo "${id}" >> "${FAILED}"; return 0
    fi
    link="${STAGING_DIR}/$(basename "${link}")"
  fi

  jq -n --arg id "${id}" --arg reads "${link}" --arg aligner "${aligner}" \
    --slurpfile ref "${RESOURCES_JSON}" --slurpfile docker "${DOCKERS_JSON}" '
    $ref[0] as $r | $docker[0] as $d
    | ($r | {primary_contigs_list, primary_contigs_fai, reference_fasta, reference_index, reference_dict,
             reference_version, reference_bwa_alt, reference_bwa_amb, reference_bwa_ann, reference_bwa_bwt,
             reference_bwa_pac, reference_bwa_sa, preprocessed_intervals, manta_region_bed,
             manta_region_bed_index, mei_bed, sd_locs_vcf, wham_include_list_bed_file})
    + ($d | {sv_pipeline_docker, sv_base_mini_docker, samtools_cloud_docker, manta_docker, scramble_docker,
             wham_docker, gatk_docker, genomes_in_the_cloud_docker, cloud_sdk_docker})
    + {sample_id: $id, bam_or_cram_file: $reads,
       bam_or_cram_index: ($reads + (if ($reads | endswith(".bam")) then ".bai" else ".crai" end)),
       # Read the original in place, and skip a metrics report that no later step uses.
       run_localize_reads: false, run_module_metrics: false}
    # DRAGEN 3.7.8 and DRAGMAP wrongly soft-clip some reads, which this flag corrects before Scramble.
    # The workflow itself only recognises one 3.7.8 build string, so pass the answer from the header.
    + (if $aligner == "." then {}
       else {is_dragen_3_7_8: ($aligner | startswith("DRAGMAP") or endswith(".3.7.8"))} end)
    | with_entries(.key |= "GatherSampleEvidence." + .)' > "${dir}/inputs.json"

  echo "[$(date +'%F %T')] ${id}: started" >&2
  if ! "${VENV_DIR}/bin/miniwdl" run "${REPO_DIR}/wdl/GatherSampleEvidence.wdl" \
      -i "${dir}/inputs.json" -d "${dir}" -o "${dir}/result.json" > "${dir}/miniwdl.log" 2>&1; then
    echo "[$(date +'%F %T')] ${id}: FAILED, see ${dir}/miniwdl.log" >&2
    echo "${id}" >> "${FAILED}"; return 0
  fi
  if ! collect "${id}" "${dir}"; then
    echo "[$(date +'%F %T')] ${id}: FAILED, an expected output is missing or empty (${dir}/result.json)" >&2
    echo "${id}" >> "${FAILED}"; return 0
  fi
  printf '%s\t%s\t%d\n' "$(date +'%F %T')" "${id}" "$((SECONDS - start))" >> "${TIMING}"
  echo "[$(date +'%F %T')] ${id}: finished in $(((SECONDS - start) / 60)) min" >&2
}

# Hard-links the outputs into evidence/<id>/. outputs.json is written last and marks completion.
collect() {
  local id=$1 dir=$2 out="${EVIDENCE_DIR}/$1" key path
  mkdir -p "${out}"
  for key in coverage_counts manta_vcf manta_index wham_vcf wham_index scramble_vcf scramble_index \
      pesr_disc pesr_disc_index pesr_split pesr_split_index pesr_sd pesr_sd_index; do
    path=$(jq -r --arg k "GatherSampleEvidence.${key}" '.outputs[$k] // empty' "${dir}/result.json")
    [[ -n "${path}" && -s "${path}" ]] || return 1
    ln -fL "${path}" "${out}/$(basename "${path}")" || return 1
  done
  cp "${dir}/miniwdl.log" "${dir}/inputs.json" "${out}/" || return 1
  jq --arg out "${out}/" '.outputs
    | with_entries(select(.value | type == "string") | .key |= ltrimstr("GatherSampleEvidence."))
    | del(.scramble_clusters, .scramble_table)
    | map_values($out + (split("/") | last))' "${dir}/result.json" > "${out}/outputs.json.tmp" || return 1
  mv "${out}/outputs.json.tmp" "${out}/outputs.json" || return 1
  rm -rf "${dir}"
  rm -f "${STAGING_DIR:?}/${id}.bam" "${STAGING_DIR}/${id}.bam.bai" "${STAGING_DIR}/${id}.cram" "${STAGING_DIR}/${id}.cram.crai"
}
export -f run_sample collect stage is_remote

: > "${FAILED}"
todo="${WORK_DIR}/todo.tsv"
awk -F'\t' -v only="${only}" 'NR>1 && ($3=="OK" || $3=="WARN") && (only=="" || $1==only || $2==only) {
  print $1 "\t" $10 "\t" $6}' "${MANIFEST}" |
  while IFS=$'\t' read -r id link aligner; do
    [[ -f "${EVIDENCE_DIR}/${id}/outputs.json" ]] || printf '%s\t%s\t%s\n' "${id}" "${link}" "${aligner}"
  done > "${todo}"
if ((limit > 0)); then
  head -n "${limit}" "${todo}" > "${todo}.tmp" && mv "${todo}.tmp" "${todo}"
fi

n=$(wc -l < "${todo}")
((n > 0)) || { log "Nothing to do. Check with --status."; exit 0; }
log "${n} samples to run, ${JOBS} at a time"
xargs -a "${todo}" -P "${JOBS}" -d '\n' -I{} bash -c 'IFS=$'"'\t'"' read -r a b c <<<"$1"; run_sample "$a" "$b" "$c"' _ {}

if [[ -s "${FAILED}" ]]; then
  die "$(wc -l < "${FAILED}") samples did not finish (${FAILED}). Fix the cause and re-run the same command."
fi
log "All requested samples finished. Average minutes per sample: $(awk -F'\t' '{s+=$3} END {printf "%.0f", s/NR/60}' "${TIMING}")"
