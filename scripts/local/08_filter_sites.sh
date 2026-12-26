#!/bin/bash
# Drops sites with weak evidence and plots SV counts per sample (FilterBatchSites).
# Look at the plots before step 09, to choose how strictly to drop outlier samples.
# Usage: bash 08_filter_sites.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
lock_steps

run_batches FilterBatchSites
log "Plots: $(jq -c ".sites_filtered_sv_count_plots // empty" "${WORK_DIR}"/state/batch.*.json | tr -d "[]\"" | tr "," " ")"
