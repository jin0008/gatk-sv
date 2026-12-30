#!/usr/bin/env python3
"""miniwdl, but every output file "x" keeps its index "x.tbi" next to it.

GATK-SV often finds an index by adding ".tbi" to the name of a file. That works in a cloud bucket,
where a task's outputs share one folder. miniwdl gives each output its own folder (out/vcf/x.vcf.gz,
out/vcf_index/x.vcf.gz.tbi), so this hard-links the index next to its file as well.
"""
import os
import sys

import WDL
from WDL.runtime import task, workflow

INDEX = ".tbi"
original_link_outputs = task.link_outputs


def file_paths(outputs):
    paths = []

    def visit(value):
        if isinstance(value, WDL.Value.File):
            paths.append(value.value)
        return value.value
    WDL.Value.rewrite_env_paths(outputs, visit)
    return paths


def add_index(path, index):
    # Never write next to the user's own data or the reference files.
    if not os.path.abspath(path).startswith(os.path.abspath(os.environ["RUNS_DIR"]) + os.sep):
        return
    if os.path.isfile(path) and os.path.isfile(index) and not os.path.lexists(path + INDEX):
        try:
            os.link(os.path.realpath(index), path + INDEX)
        except FileExistsError:  # another thread was first
            pass


def link_outputs(cache, outputs, run_dir, **options):
    paths = file_paths(outputs)
    indexes = {}
    for path in set(paths):
        if path.endswith(INDEX):
            indexes.setdefault(os.path.basename(path), []).append(path)
    for path in paths:
        found = indexes.get(os.path.basename(path) + INDEX, [])
        if len(found) > 1:  # the same name in an array: take the one at the same position
            position = os.path.basename(os.path.dirname(path))
            found = [f for f in found if os.path.basename(os.path.dirname(f)) == position]
        if len(found) == 1:
            add_index(path, found[0])
    linked = original_link_outputs(cache, outputs, run_dir, **options)
    for source, path in zip(paths, file_paths(linked)):
        add_index(path, source + INDEX)
    return linked


if __name__ == "__main__":
    task.link_outputs = workflow.link_outputs = link_outputs
    from WDL.CLI import main
    sys.exit(main())
