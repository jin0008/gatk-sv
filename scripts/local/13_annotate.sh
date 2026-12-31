#!/bin/bash
# Adds genomic disorder CNVs, then genes and population frequencies
# (CallGenomicDisorderCNVs, IntegrateGDVcf, AnnotateVcf).
# Usage: bash 13_annotate.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
lock_steps

# The read-depth matrix still has the samples dropped in step 09, so this needs the full ploidy table.
while read -r batch; do
  table=$(jq -c '.outputs["GenerateBatchMetrics.ploidy_table"]' "${RUNS_DIR}/GenerateBatchMetrics/${batch}/result.json")
  run_module CallGenomicDisorderCNVs --batch "${batch}" --set "ploidy_table=${table}" </dev/null
done < <(jq -r 'keys_unsorted[]' "${WORK_DIR}/state/batches.json")
run_module IntegrateGDVcf
run_module AnnotateVcf
log "Final VCF: $(jq -r .annotated_vcf "${WORK_DIR}/state/cohort.json")"
