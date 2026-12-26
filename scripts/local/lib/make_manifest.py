#!/usr/bin/env python3
"""Find and check BAM/CRAM files across drives, then write a manifest and links."""
import argparse
import collections
import hashlib
import itertools
import os
import re
import sys

import pysam

FORBIDDEN = ("chr", "name", "DEL", "DUP", "CPX", "CHROM")
COLUMNS = ["sample_id", "source_name", "status", "format", "size_gb", "aligner",
           "header_sm", "reads", "index", "link", "notes"]


def find_reads(roots, suffixes, depth):
    """Yield (name, path) for <...>/<name>/<name><suffix> under each root."""
    seen = set()
    for root in roots:
        if not os.path.isdir(root):
            sys.exit(f"ERROR: DATA_ROOTS entry not found (drive not mounted?): {root}")
        base = root.rstrip("/").count("/")
        for folder, subdirs, files in os.walk(root, onerror=lambda e: print(f"skipped: {e}", file=sys.stderr)):
            if folder.count("/") - base >= depth:
                subdirs[:] = []
            subdirs.sort()
            name = os.path.basename(folder)
            for suffix in suffixes:
                path = os.path.join(folder, name + suffix)
                if name + suffix in files and os.path.realpath(path) not in seen:
                    seen.add(os.path.realpath(path))
                    yield name, path


def find_index(path):
    ext = ".bai" if path.endswith(".bam") else ".crai"
    for candidate in (path + ext, os.path.splitext(path)[0] + ext):
        if os.path.exists(candidate):
            return candidate
    return None


def bad_id(name):
    return (not re.fullmatch(r"\w+", name, re.ASCII) or name.isdigit() or
            any(s in name for s in FORBIDDEN))


def read_names(path):
    """Folder names whose sample should go by another name."""
    names = {}
    if path:
        with open(path) as handle:
            for line in handle:
                if line.strip() and not line.startswith("#"):
                    folder, name = line.split()
                    names[folder] = name
    return names


def previous_ids(path):
    """IDs from an earlier manifest, so that finished samples keep theirs."""
    if not os.path.exists(path):
        return {}
    with open(path) as handle:
        rows = [line.rstrip("\n").split("\t") for line in handle][1:]
    return {row[1]: row[0] for row in rows}


def safe_ids(names, known):
    """Map each name to an ID that meets the GATK-SV sample ID rules; valid names are kept."""
    ids = {}
    for name in names:
        if name in known:
            ids[name] = known[name]
        elif bad_id(name) or any(name != other and name in other for other in [*names, *known.values()]):
            digest = hashlib.sha1(name.encode()).hexdigest()[:8]
            ids[name] = "s_" + re.sub(r"[^0-9a-z]+", "_", name.lower()) + "_" + digest
            if bad_id(ids[name]):
                ids[name] = "s_" + digest + "_x"
        else:
            ids[name] = name
    for a, b in itertools.permutations(ids.values(), 2):
        if a in b:
            sys.exit(f"ERROR: sample ID {a} is part of {b}. Rename the new sample folder.")
    return ids


def dict_contigs(path, primary):
    contigs = {}
    with open(path) as handle:
        for line in handle:
            if line.startswith("@SQ"):
                tags = dict(f.split(":", 1) for f in line.rstrip("\n").split("\t")[1:])
                if tags["SN"] in primary:
                    contigs[tags["SN"]] = (int(tags["LN"]), tags.get("M5"))
    return contigs


def check(row, contigs):
    """Return (errors, warnings) for one file and fill in header fields."""
    errors, warnings = [], []
    path, index = row["reads"], row["index"]
    if not index:
        errors.append("index missing")
    elif os.path.getmtime(index) < os.path.getmtime(path) - 1:
        warnings.append("index older than reads")
    try:
        with pysam.AlignmentFile(path, check_sq=False) as handle:
            header = str(handle.header)
            handle.check_truncation()
    except (OSError, ValueError) as error:
        return errors + [f"unreadable or truncated: {error}"], warnings

    if row["format"] == "cram":
        with open(path, "rb") as handle:
            magic = handle.read(6)
        if magic[4:6] > b"\x03\x00":
            # The samtools and htslib versions in the Manta and Wham images cannot decode it.
            errors.append(f"CRAM {magic[4]}.{magic[5]} is too new; convert with samtools view -C "
                          "--output-fmt-option version=3.0")

    found, samples, aligner = {}, set(), ""
    for line in header.splitlines():
        fields = line.split("\t")
        tags = dict((k.strip(), v.strip()) for k, v in (f.split(":", 1) for f in fields[1:] if ":" in f))
        if fields[0] == "@SQ":
            found[tags["SN"]] = (int(tags["LN"]), tags.get("M5"))
        elif fields[0] == "@RG":
            samples.add(tags.get("SM", ""))
        elif fields[0] == "@PG" and "DRAGEN SW build" in tags.get("ID", ""):
            aligner = "DRAGEN " + tags.get("VN", "unknown")
        elif fields[0] == "@PG" and tags.get("ID", "").startswith("DRAGEN-OS"):
            # Open-source DRAGEN mapper (DRAGMAP)
            aligner = "DRAGMAP " + tags.get("VN", "unknown")
        elif fields[0] == "@PG" and not aligner and tags.get("PN", tags.get("ID", "")) == "bwa":
            aligner = "bwa " + tags.get("VN", "unknown")
    row["aligner"] = aligner
    row["header_sm"] = ",".join(sorted(samples))

    wrong = [c for c, (length, _) in contigs.items() if found.get(c, (None,))[0] != length]
    if wrong:
        errors.append("not hg38 with chr names: " + ",".join(wrong[:3]))
    else:
        masked = [c for c, (_, m5) in contigs.items() if m5 and found[c][1] and found[c][1].lower() != m5.lower()]
        if masked:
            # A CRAM can only be decoded with the exact sequence that it was written with.
            message = "reference sequence differs from Broad hg38: " + ",".join(masked[:3])
            (errors if row["format"] == "cram" else warnings).append(message)
    samples -= {"", "none"}
    if not samples:
        warnings.append("no sample name in header")
    elif len(samples) > 1:
        warnings.append(f"{len(samples)} sample names in header")
    elif row["source_name"] not in samples:
        warnings.append("sample name differs from the one in the header")
    if not aligner:
        warnings.append("no known aligner in header")
    elif aligner.startswith("DRAGEN") and not aligner.endswith((".3.4.12", ".3.7.8")):
        warnings.append("DRAGEN version not validated by GATK-SV (3.4.12, 3.7.8)")
    return errors, warnings


def interleave(rows):
    """Order rows so that neighbours sit on different drives."""
    by_drive = collections.defaultdict(list)
    for row in rows:
        by_drive[os.stat(row["reads"]).st_dev].append(row)
    return [r for group in itertools.zip_longest(*by_drive.values()) for r in group if r]


def relink(target, link):
    if os.path.islink(link):
        if os.readlink(link) == target:
            return
        os.unlink(link)
    os.symlink(target, link)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--roots", nargs="+", required=True)
    parser.add_argument("--suffixes", nargs="+", required=True)
    parser.add_argument("--depth", type=int, required=True)
    parser.add_argument("--prefer", choices=["bam", "cram"], required=True)
    parser.add_argument("--ref-dict", required=True)
    parser.add_argument("--contigs", required=True)
    parser.add_argument("--names", default="")
    parser.add_argument("--exclude", nargs="*", default=[])
    parser.add_argument("--links", required=True)
    parser.add_argument("--out", required=True)
    args = parser.parse_args()

    with open(args.contigs) as handle:
        contigs = dict_contigs(args.ref_dict, set(handle.read().split()))

    names = read_names(args.names)
    by_name = collections.defaultdict(list)
    for name, path in find_reads(args.roots, args.suffixes, args.depth):
        by_name[names.get(name, name)].append(path)
    if not by_name:
        sys.exit("ERROR: no samples found. Check DATA_ROOTS, READS_SUFFIXES and SEARCH_DEPTH.")

    ids = safe_ids(sorted(by_name), previous_ids(args.out))
    rows = []
    for name, paths in sorted(by_name.items()):
        folders = {os.path.dirname(p) for p in paths}
        if len(folders) == 1:
            preferred = [p for p in paths if p.endswith("." + args.prefer)]
            paths = (preferred or paths)[:1]
        for path in paths:
            row = dict.fromkeys(COLUMNS, "")
            row.update(sample_id=ids[name], source_name=name, reads=os.path.abspath(path),
                       index=os.path.abspath(find_index(path)) if find_index(path) else "",
                       format=path.rsplit(".", 1)[1],
                       size_gb=f"{os.path.getsize(path) / 1e9:.1f}")
            if name in args.exclude:
                row.update(status="EXCLUDED", notes="listed in EXCLUDE_SAMPLES")
                rows.append(row)
                continue
            errors, warnings = check(row, contigs)
            if len(folders) > 1:
                errors.insert(0, "same sample in several folders (keep one)")
            row["status"] = "FAIL" if errors else "WARN" if warnings else "OK"
            row["notes"] = "; ".join(errors + warnings)
            rows.append(row)

    rows = interleave(rows)
    for row in rows:
        if row["status"] not in ("OK", "WARN"):
            continue
        # One consistent name per sample, with the index where every tool looks for it.
        link = os.path.join(args.links, f"{row['sample_id']}.{row['format']}")
        relink(row["reads"], link)
        relink(row["index"], link + (".bai" if row["format"] == "bam" else ".crai"))
        row["link"] = link

    temporary = args.out + ".tmp"
    with open(temporary, "w") as handle:
        handle.write("\t".join(COLUMNS) + "\n")
        for row in rows:
            handle.write("\t".join(row[c] or "." for c in COLUMNS) + "\n")
    os.replace(temporary, args.out)

    count = collections.Counter(r["status"] for r in rows)
    print(f"{len(by_name)} samples: {count['OK']} OK, {count['WARN']} WARN, {count['FAIL']} FAIL, "
          f"{count['EXCLUDED']} EXCLUDED files")
    unknown = sorted(set(args.exclude) - set(by_name))
    if unknown:
        print("WARNING: not found, from EXCLUDE_SAMPLES: " + ", ".join(unknown))
    versions = collections.Counter(r["aligner"] or "unknown" for r in rows)
    print("Aligners: " + ", ".join(f"{v} ({n})" for v, n in versions.most_common()))
    for note, n in collections.Counter(x for r in rows if r["notes"] for x in r["notes"].split("; ")).most_common(20):
        print(f"  {n:4d}  {note}")


if __name__ == "__main__":
    main()
