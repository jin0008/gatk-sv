#!/bin/bash
# Tests every candidate SV against the read evidence (GenerateBatchMetrics).
# Usage: bash 07_batch_metrics.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
lock_steps

run_batches GenerateBatchMetrics
