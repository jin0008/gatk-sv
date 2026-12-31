# shellcheck shell=bash
# Copy to config.sh and edit. config.sh is git-ignored.

# Scratch, evidence and logs. Must be one filesystem (hard links are used), ideally NVMe.
WORK_DIR=/path/to/nvme/gatksv

# hg38 resources (about 23 GB). A slower disk is fine.
REF_DIR=/path/to/nvme/gatksv/ref

# Top-level folders to search, one per drive. Folders without samples are fine.
DATA_ROOTS=(
  /media/USER/drive1
  /media/USER/drive2
)

# Expected layout: <root>/.../<sample>/<sample><suffix>
READS_SUFFIXES=(.dedup.bam .dedup.cram)
# How many folder levels below each root to search.
SEARCH_DEPTH=6
# Used when one folder holds both formats. BAM avoids a large temporary conversion in Wham.
PREFER_FORMAT=bam

# Samples to process at the same time in step 02. Each uses about 14-16 threads at its peak.
JOBS=6
# Step 02 will not start a new sample when WORK_DIR has less free space than this.
MIN_FREE_GB=200

# Optional, step 03: a tab-separated PED that uses the sample folder names, for relatives and stated sex.
FAMILY_PED=
# Read length, used to turn read counts into coverage.
READ_LENGTH=151

# Name used in the cohort-level output files. Letters, digits and underscores only.
COHORT_NAME=cohort

# Optional, step 01: a file with "folder_name correct_name" on each line, for samples in a misnamed folder.
SAMPLE_NAMES=

# Optional, step 01: samples to leave out, e.g. duplicates of the same person. No file is deleted.
EXCLUDE_SAMPLES=()

# Optional, step 02: folders on a network drive (NAS). They must also be in DATA_ROOTS and stay mounted.
# Each sample is copied to WORK_DIR/staging first, and the copy is removed when the sample is finished.
COPY_FIRST=()
