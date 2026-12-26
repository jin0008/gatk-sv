#!/bin/bash
# Runs EvidenceQC (depth, sex, dosage bias, raw call counts) on all samples finished in step 02,
# then writes files for you to review: WORK_DIR/qc/sample_review.tsv and WORK_DIR/qc/cohort.ped.
# Usage: bash 03_evidence_qc.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

QC_DIR="${WORK_DIR}/qc"
dir="${RUNS_DIR}/evidence_qc"
mkdir -p "${QC_DIR}" "${dir}"
exec 9>"${WORK_DIR}/03.lock"
flock -n 9 || die "03_evidence_qc.sh is already running"

# Only samples in the manifest: evidence of a renamed or removed sample may still be on disk.
outputs=()
while read -r id; do
  if [[ -f "${EVIDENCE_DIR}/${id}/outputs.json" ]]; then outputs+=("${EVIDENCE_DIR}/${id}/outputs.json"); fi
done < <(awk -F'\t' 'NR>1 && ($3=="OK" || $3=="WARN") {print $1}' "${MANIFEST}")
((${#outputs[@]} > 0)) || die "No finished samples. Run 02_sample_evidence.sh first."
n=${#outputs[@]}
((n >= 2)) || die "EvidenceQC compares samples with each other; it needs at least 2 (100 or more is best)."
((n <= 500)) || die "EvidenceQC takes at most 500 samples at a time."
bash "${LOCAL_DIR}/02_sample_evidence.sh" --status | tail -1 >&2
log "Running EvidenceQC on ${n} samples"

# One object per sample, so every list below keeps the same order.
for f in "${outputs[@]}"; do jq --arg id "$(basename "$(dirname "$f")")" '. + {id: $id}' "$f"; done |
  jq -s --slurpfile ref "${RESOURCES_JSON}" --slurpfile docker "${DOCKERS_JSON}" '
    ($ref[0] | {wgd_scoring_mask, genome_file})
    + ($docker[0] | {sv_base_mini_docker, sv_base_docker, sv_pipeline_docker, sv_pipeline_qc_docker})
    + {batch: "cohort_qc", run_vcf_qc: true, samples: map(.id), counts: map(.coverage_counts),
       manta_vcfs: map(.manta_vcf), wham_vcfs: map(.wham_vcf), scramble_vcfs: map(.scramble_vcf)}
    | with_entries(.key |= "EvidenceQC." + .)' > "${dir}/inputs.json"

if ! "${VENV_DIR}/bin/miniwdl" run "${REPO_DIR}/wdl/EvidenceQC.wdl" -i "${dir}/inputs.json" \
    -d "${dir}" -o "${dir}/result.json" > "${dir}/miniwdl.log" 2>&1; then
  die "EvidenceQC failed, see ${dir}/miniwdl.log"
fi

result() { jq -er --arg k "EvidenceQC.$1" '.outputs[$k]' "${dir}/result.json"; }
for key in qc_table ploidy_plots WGD_scores WGD_dist bincov_median; do
  path=$(result "${key}") || die "Missing output ${key}"
  ln -fL "${path}" "${QC_DIR}/$(basename "${path}")"
done
tar -xzf "$(result ploidy_plots)" -C "${QC_DIR}" --no-same-owner

"${VENV_DIR}/bin/python" "${LOCAL_DIR}/lib/review_qc.py" --table "$(result qc_table)" \
  --manifest "${MANIFEST}" --family-ped "${FAMILY_PED:-}" --read-length "${READ_LENGTH:-151}" --out "${QC_DIR}"
log "Plots are in ${QC_DIR}/ploidy_est. Review the two files above before the next step."
