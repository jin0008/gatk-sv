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
done < <(jq -r 'keys_unsorted[]' "${batches_json}")
