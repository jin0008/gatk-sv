#!/bin/bash
# Drops samples with an unusual number of SVs (FilterBatchSamples), and samples you name.
# Usage: bash 09_filter_samples.sh [IQR_CUTOFF [SAMPLE ...]]
#   IQR_CUTOFF  drop samples further than this many IQRs from the median count of any SV type.
#               Default 10000, which keeps every sample (the GATK-SV default). Step 08 plots use 6.
#   SAMPLE      also drop this sample. Steps 04-08 need not run again.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
lock_steps

cutoff="${1:-10000}"
[[ "${cutoff}" =~ ^[0-9]+$ ]] || die "IQR_CUTOFF must be a whole number"
shift || true
batches_json="${WORK_DIR}/state/batches.json"
for sample in "$@"; do
  jq -e --arg s "${sample}" 'any(.[][]; . == $s)' "${batches_json}" >/dev/null || die "No sample ${sample} in any batch"
done
while read -r batch; do
  # shellcheck disable=SC2016 # jq variables
  exclude=$(jq -c --arg b "${batch}" '[.[$b][] | select(IN($ARGS.positional[]))]' "${batches_json}" --args "$@")
  run_module FilterBatchSamples --batch "${batch}" --set "N_IQR_cutoff=${cutoff}" --set "exclude_samples=${exclude}" </dev/null

  # GenotypeBatch calls every sample in the ploidy table, so give it a table without the dropped samples.
  state="${WORK_DIR}/state/batch.${batch}.json"
  samples=$(jq -r .filtered_batch_samples_file "${state}")
  all=$(jq -r '.outputs["GenerateBatchMetrics.ploidy_table"]' "${RUNS_DIR}/GenerateBatchMetrics/${batch}/result.json")
  table="$(dirname "${samples}")/ploidy_table.tsv"
  awk -F'\t' 'NR == FNR {keep[$1]; next} FNR == 1 || $1 in keep' "${samples}" "${all}" > "${table}.tmp"
  [[ $(($(wc -l < "${table}.tmp") - 1)) == $(wc -l < "${samples}") ]] || die "${all} does not have every sample of ${samples}"
  if cmp -s "${table}.tmp" "${table}"; then rm "${table}.tmp"; else mv "${table}.tmp" "${table}"; fi
  jq --arg t "${table}" '.ploidy_table = $t' "${state}" > "${state}.tmp" && mv "${state}.tmp" "${state}"
  log "${batch}: $(wc -l < "${samples}") samples left"
done < <(jq -r 'keys_unsorted[]' "${batches_json}")
