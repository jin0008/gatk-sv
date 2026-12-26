#!/bin/bash
# Clusters the calls of each caller within a batch (ClusterBatch).
# Usage: bash 06_cluster_batch.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
lock_steps

run_batches ClusterBatch
