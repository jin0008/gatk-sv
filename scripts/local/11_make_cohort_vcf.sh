#!/bin/bash
# Combines batches, resolves complex SVs and cleans up the VCF
# (CombineBatches, ResolveComplexVariants, GenotypeComplexVariants, CleanVcf).
# Usage: bash 11_make_cohort_vcf.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
lock_steps

for module in CombineBatches ResolveComplexVariants GenotypeComplexVariants CleanVcf; do
  run_module "${module}"
done
