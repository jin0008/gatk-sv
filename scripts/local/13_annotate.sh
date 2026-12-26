#!/bin/bash
# Adds genomic disorder CNVs, then genes and population frequencies
# (CallGenomicDisorderCNVs, IntegrateGDVcf, AnnotateVcf).
# Usage: bash 13_annotate.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
lock_steps

run_batches CallGenomicDisorderCNVs
run_module IntegrateGDVcf
run_module AnnotateVcf
log "Final VCF: $(jq -r .annotated_vcf "${WORK_DIR}/state/cohort.json")"
