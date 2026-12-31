#!/usr/bin/env python3
"""miniwdl with two additions for files "x" that have an index "x.tbi".

GATK-SV often finds an index by adding ".tbi" to the name of a file. That works in a cloud bucket,
where a task's outputs share one folder. miniwdl gives each output its own folder (out/vcf/x.vcf.gz,
out/vcf_index/x.vcf.gz.tbi), so this hard-links the index next to its file as well.

Tasks may also mark an input as "localization_optional" in parameter_meta: GATK then reads it straight
from the bucket, where it finds the index by itself, so some tasks do not declare one. miniwdl only
shows a container its declared inputs, so this adds the index of such inputs.
"""
import os
import sys

import WDL
from WDL.runtime import task, workflow

INDEX = ".tbi"
original_link_outputs = task.link_outputs
original_eval_task_inputs = task._eval_task_inputs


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


def eval_task_inputs(logger, wdl_task, inputs, container, *args):
    result = original_eval_task_inputs(logger, wdl_task, inputs, container, *args)
    streamed = {name for name, meta in wdl_task.parameter_meta.items()
                if isinstance(meta, dict) and meta.get("localization_optional")}
    for path in file_paths(inputs.filter(lambda b: b.name in streamed)):
        index, inside = path + INDEX, container.input_path_map[path] + INDEX
        if os.path.isfile(index) and index not in container.input_path_map \
                and inside not in container.input_path_map_rev:
            container.input_path_map[index] = inside
            container.input_path_map_rev[inside] = index
    return result


if __name__ == "__main__":
    task.link_outputs = workflow.link_outputs = link_outputs
    task._eval_task_inputs = eval_task_inputs
    from WDL.CLI import main
    sys.exit(main())
