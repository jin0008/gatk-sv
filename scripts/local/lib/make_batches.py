#!/usr/bin/env python3
"""Read the reviewed QC files and write the batches and the PED file that all later steps use."""
import argparse
import csv
import json
import os
import re
import sys


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--qc", required=True)
    parser.add_argument("--evidence", required=True)
    parser.add_argument("--out", required=True)
    args = parser.parse_args()

    with open(os.path.join(args.qc, "sample_review.tsv")) as handle:
        rows = list(csv.DictReader(handle, delimiter="\t"))
    with open(os.path.join(args.qc, "cohort.ped")) as handle:
        ped = [line.split() for line in handle if line.strip() and not line.startswith("#")]

    problems, batches = [], {}
    for row in rows:
        sample, include, batch = row["sample_id"], row["include"].strip().lower(), row["batch"].strip()
        if include not in ("yes", "no"):
            problems.append(f"{sample}: include must be yes or no, not '{row['include']}'")
        if include != "yes":
            continue
        if not re.fullmatch(r"\w+", batch, re.ASCII):
            problems.append(f"{sample}: batch may only have letters, digits and underscores, not '{batch}'")
        if not os.path.exists(os.path.join(args.evidence, sample, "outputs.json")):
            problems.append(f"{sample}: step 02 has not finished")
        batches.setdefault(batch, []).append(sample)
    included = {s for samples in batches.values() for s in samples}
    by_id = {}
    for fields in ped:
        if len(fields) != 6 or fields[4] not in ("0", "1", "2"):
            problems.append(f"cohort.ped: bad line: {' '.join(fields)}")
        elif fields[1] in by_id:
            problems.append(f"cohort.ped: {fields[1]} is there twice")
        else:
            by_id[fields[1]] = fields
    problems += [f"cohort.ped: {s} is missing" for s in sorted(included - set(by_id))]
    if not included:
        problems.append("no samples are included")
    if problems:
        sys.exit("ERROR: fix these in " + args.qc + ":\n  " + "\n  ".join(problems))

    os.makedirs(args.out, exist_ok=True)
    ped_path, batches_path = os.path.join(args.out, "cohort.ped"), os.path.join(args.out, "batches.json")
    workspace_path = os.path.join(args.out, "workspace.json")
    if os.path.exists(batches_path):
        with open(batches_path) as handle:
            if json.load(handle) != batches:
                sys.exit(f"ERROR: the samples or batches changed after an earlier run. To start again from step 04, "
                         f"rename {args.out} first.")
    with open(ped_path, "w") as handle:
        for sample in sorted(included):
            family, _, father, mother, sex, phenotype = by_id[sample]
            parents = [p if p in included else "0" for p in (father, mother)]
            handle.write("\t".join([family, sample, *parents, sex, phenotype]) + "\n")
    workspace = {}
    if os.path.exists(workspace_path):
        with open(workspace_path) as handle:
            workspace = json.load(handle)
    with open(workspace_path, "w") as handle:
        json.dump({**workspace, "cohort_ped_file": os.path.abspath(ped_path)}, handle, indent=2)
    with open(batches_path, "w") as handle:
        json.dump(batches, handle, indent=2)
    for batch, samples in batches.items():
        print(f"{batch}: {len(samples)} samples")
        if len(samples) < 100:
            print("  GATK-SV recommends 100 to 500 samples in a batch. Fewer is fine for a trial run, "
                  "but its calls are less reliable.")


if __name__ == "__main__":
    main()
