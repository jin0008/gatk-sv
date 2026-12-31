#!/bin/bash
# Refines complex SVs, compares with the raw calls and filters genotypes
# (RefineComplexVariants, JoinRawCalls, SVConcordance, ScoreGenotypes, FilterGenotypes).
# Usage: bash 12_refine_filter.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
lock_steps

for module in RefineComplexVariants JoinRawCalls SVConcordance ScoreGenotypes FilterGenotypes; do
  run_module "${module}"
done
