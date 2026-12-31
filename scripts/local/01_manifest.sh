#!/bin/bash
# Finds samples on every drive, checks them, and links them under WORK_DIR/links.
# Original files are only read. Re-run it whenever samples are added or fixed.
# Usage: bash 01_manifest.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
[[ -f "${RESOURCES_JSON}" && -x "${VENV_DIR}/bin/python" ]] || die "Run 00_setup.sh first"
declare -p EXCLUDE_SAMPLES &>/dev/null || EXCLUDE_SAMPLES=()
mkdir -p "${LINKS_DIR}"

"${VENV_DIR}/bin/python" "${LOCAL_DIR}/lib/make_manifest.py" \
  --roots "${DATA_ROOTS[@]}" \
  --suffixes "${READS_SUFFIXES[@]}" \
  --depth "${SEARCH_DEPTH}" \
  --prefer "${PREFER_FORMAT}" \
  --ref-dict "$(jq -r .reference_dict "${RESOURCES_JSON}")" \
  --contigs "$(jq -r .primary_contigs_list "${RESOURCES_JSON}")" \
  --names "${SAMPLE_NAMES:-}" \
  --exclude "${EXCLUDE_SAMPLES[@]}" \
  --links "${LINKS_DIR}" \
  --out "${MANIFEST}"

log "Review ${MANIFEST}. Only rows with status OK or WARN are used."
log "Then try one sample: bash 02_sample_evidence.sh --limit 1"
