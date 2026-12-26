#!/bin/bash
# Merges the sites of all batches and genotypes every sample at every site
# (MergeBatchSites, GenotypeBatch, RegenotypeCNVs).
# Usage: bash 10_genotype.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
lock_steps

run_module MergeBatchSites
run_batches GenotypeBatch
run_module RegenotypeCNVs
