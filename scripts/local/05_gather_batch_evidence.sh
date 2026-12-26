#!/bin/bash
# Merges the evidence of each batch and calls CNVs from read depth (GatherBatchEvidence).
# Usage: bash 05_gather_batch_evidence.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
lock_steps

run_batches GatherBatchEvidence
