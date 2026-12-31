#!/bin/bash
# Merges the sites of all batches and genotypes every sample at every site
# (MergeBatchSites, GenotypeBatch, RegenotypeCNVs).
# Usage: bash 10_genotype.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
lock_steps

run_module MergeBatchSites
run_batches GenotypeBatch
while read -r batch; do
  "${VENV_DIR}/bin/python" "${LOCAL_DIR}/lib/keep_samples.py" "${batch}" </dev/null
done < <(jq -r 'keys_unsorted[]' "${WORK_DIR}/state/batches.json")
run_module RegenotypeCNVs
