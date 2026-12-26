#!/bin/bash
# Drops samples with an unusual number of SVs (FilterBatchSamples).
# Usage: bash 09_filter_samples.sh [IQR_CUTOFF]
#   IQR_CUTOFF  drop samples further than this many IQRs from the median count of any SV type.
#               Default 10000, which keeps every sample (the GATK-SV default). Step 08 plots use 6.
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
lock_steps

cutoff="${1:-10000}"
[[ "${cutoff}" =~ ^[0-9]+$ ]] || die "IQR_CUTOFF must be a whole number"
run_batches FilterBatchSamples --set "N_IQR_cutoff=${cutoff}"
