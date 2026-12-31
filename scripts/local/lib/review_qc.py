#!/usr/bin/env python3
"""Turn the EvidenceQC table into a short review list and a PED file."""
import argparse
import csv
import os
import statistics

SEX_CODES = {"MALE": "1", "FEMALE": "2"}
BIN_SIZE = 100
# Cutoffs suggested in scripts/notebooks/SampleQC.ipynb. They only add flags; you decide.
MIN_COVERAGE, MAX_WGD_MAD, MAX_NONDIPLOID, MAX_CALL_OUTLIERS = 30, 6, 500, 30
AUTOSOME_RANGE = (1.8, 2.2)
AUTOSOMES = [f"chr{i}_CopyNumber" for i in range(1, 23)]
COLUMNS = ["sample_id", "source_name", "include", "batch", "flags", "coverage", "sex", "chrX", "chrY",
           "wgd_score", "nondiploid_bins"]


def read_tsv(path):
    with open(path) as handle:
        return list(csv.DictReader(handle, delimiter="\t"))


def number(value):
    return float(value) if value not in (None, "", "NA", "nan") else 0.0


def assign_sex(row):
    """Same rules as compute_sex_assignments in SampleQC.ipynb."""
    sex, x, y = row["sex_assignment"], number(row["chrX_CopyNumber"]), number(row["chrY_CopyNumber"])
    if sex in ("MALE", "TURNER") and 0.1 < y < 0.8:
        return "MALE"
    if y <= 0.1 and 1.2 < x < 1.7:
        return "MOSAIC"
    return sex


def write(path, lines):
    """Never replace a file that may have been edited by hand."""
    text = "\n".join(lines) + "\n"
    if os.path.exists(path):
        with open(path) as handle:
            if handle.read() == text:
                return path
        base, ext = os.path.splitext(path)
        path = f"{base}.new{ext}"
        print(f"Kept your existing file; the new version is {path}")
    with open(path, "w") as handle:
        handle.write(text)
    return path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--table", required=True)
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--family-ped", default="")
    parser.add_argument("--read-length", type=int, required=True)
    parser.add_argument("--out", required=True)
    args = parser.parse_args()

    names = {r["sample_id"]: r["source_name"] for r in read_tsv(args.manifest)}
    ids = {name: sample for sample, name in names.items()}
    rows = sorted(read_tsv(args.table), key=lambda r: r["sample_id"])
    scores = [number(r["wgd_score"]) for r in rows]
    middle = statistics.median(scores)
    mad = statistics.median(abs(s - middle) for s in scores)

    # The family PED uses the original folder names.
    family = {}
    if args.family_ped:
        with open(args.family_ped) as handle:
            for line in handle:
                f = line.rstrip("\n").split("\t")
                if line.strip() and not line.startswith("#"):
                    family[ids.get(f[1], f[1])] = [f[0], ids.get(f[2], "0"), ids.get(f[3], "0"), f[4], f[5]]

    review, ped = ["\t".join(COLUMNS)], []
    flagged = 0
    for row in rows:
        sample, flags = row["sample_id"], []
        coverage = number(row["median_coverage"]) * args.read_length / BIN_SIZE
        wgd, nondiploid, sex = number(row["wgd_score"]), number(row["nondiploid_bins"]), assign_sex(row)
        if coverage < MIN_COVERAGE:
            flags.append(f"coverage below {MIN_COVERAGE}x")
        if mad and abs(wgd - middle) > MAX_WGD_MAD * mad:
            flags.append("dosage bias (WGD) outlier")
        if nondiploid > MAX_NONDIPLOID:
            flags.append("many non-diploid bins")
        odd = [c.split("_")[0] for c in AUTOSOMES if not AUTOSOME_RANGE[0] <= number(row[c]) <= AUTOSOME_RANGE[1]]
        if odd:
            flags.append("unusual copy number: " + ",".join(odd))
        for kind in ("high", "low"):
            count = number(row.get(f"overall_{kind}_outlier"))
            if count > MAX_CALL_OUTLIERS:
                flags.append(f"SV call counts too {kind}")
        if sex not in SEX_CODES:
            flags.append(f"sex: {sex}")
        fam, father, mother, stated, phenotype = family.get(sample, [sample, "0", "0", "0", "0"])
        if stated in ("1", "2") and stated != SEX_CODES.get(sex):
            flags.append("sex differs from family PED (possible swap)")
        flagged += bool(flags)
        review.append("\t".join([sample, names.get(sample, sample), "yes", "batch1", "; ".join(flags) or ".", f"{coverage:.1f}",
                                 sex, f"{number(row['chrX_CopyNumber']):.2f}", f"{number(row['chrY_CopyNumber']):.2f}",
                                 f"{wgd:.3f}", f"{nondiploid:.0f}"]))
        ped.append("\t".join([fam, sample, father, mother, SEX_CODES.get(sex, "0"), phenotype]))

    print(f"{len(rows)} samples, {flagged} with flags")
    print("Review (set include to no to drop a sample):", write(os.path.join(args.out, "sample_review.tsv"), review))
    print("PED:", write(os.path.join(args.out, "cohort.ped"), ped))


if __name__ == "__main__":
    main()
