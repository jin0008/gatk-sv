#!/usr/bin/env python3
"""Remove the samples dropped in step 09 from the VCFs of GenotypeBatch.

GenotypeBatch genotypes every sample in the read-depth matrix of the batch, so the dropped samples
come back, while RegenotypeCNVs and the cohort modules expect only the samples that are left.
"""
import hashlib
import json
import os
import sys

import pysam
import pysam.bcftools

NAMES = ("genotyped_depth_vcf", "genotyped_pesr_vcf")


def keep(source, samples_file, samples):
    with pysam.VariantFile(source) as vcf:
        present = list(vcf.header.samples)
    missing = sorted(set(samples) - set(present))
    if missing:
        sys.exit(f"ERROR: {source} lacks {', '.join(missing)}")
    if present == samples:
        return source
    # The folder is named after the samples, so that another choice in step 09 gives new paths.
    digest = hashlib.sha256("\n".join(samples).encode()).hexdigest()[:10]
    out = os.path.join(os.path.dirname(source), f"kept_{len(samples)}_{digest}", os.path.basename(source))
    if not os.path.exists(out + ".tbi"):
        os.makedirs(os.path.dirname(out), exist_ok=True)
        # --no-update: keep AC, AN and other INFO fields as GenotypeBatch wrote them.
        pysam.bcftools.view("--no-update", "-S", samples_file, "-Oz", "-o", out, source, catch_stdout=False)
        pysam.tabix_index(out, preset="vcf", force=True)
    return out


def main():
    work_dir, batch = os.environ["WORK_DIR"], sys.argv[1]
    state_path = os.path.join(work_dir, "state", f"batch.{batch}.json")
    with open(state_path) as handle:
        state = json.load(handle)
    with open(os.path.join(os.environ["RUNS_DIR"], "GenotypeBatch", batch, "result.json")) as handle:
        outputs = json.load(handle)["outputs"]
    with open(state["filtered_batch_samples_file"]) as handle:
        samples = handle.read().split()
    for name in NAMES:
        state[name] = keep(outputs["GenotypeBatch." + name], state["filtered_batch_samples_file"], samples)
        state[name + "_index"] = state[name] + ".tbi"
    with open(state_path + ".tmp", "w") as handle:
        json.dump(state, handle, indent=2)
    os.replace(state_path + ".tmp", state_path)
    print(f"{batch}: {len(samples)} samples in the genotyped VCFs")


if __name__ == "__main__":
    main()
