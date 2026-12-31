#!/bin/bash
# Fixes the samples and batches from the files you reviewed after step 03, then trains the gCNV
# read-depth model of each batch on up to 100 of its samples (TrainGCNV).
# Usage: bash 04_train_gcnv.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
lock_steps

"${VENV_DIR}/bin/python" "${LOCAL_DIR}/lib/make_batches.py" \
  --qc "${WORK_DIR}/qc" --evidence "${EVIDENCE_DIR}" --out "${WORK_DIR}/state"
run_batches TrainGCNV
