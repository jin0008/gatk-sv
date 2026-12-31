#!/usr/bin/env python3
"""Run one GATK-SV WDL module with miniwdl.

Inputs come from the same templates that Terra uses (inputs/templates/terra_workspaces/cohort_mode).
Where Terra keeps results in data tables, this keeps them in small JSON files in WORK_DIR/state:
  workspace.json    ${workspace.NAME}
  cohort.json       ${this.NAME} in cohort modules
  batch.<ID>.json   ${this.NAME} in batch modules, ${this.sample_sets.NAME} in cohort modules
  batches.json      the samples of each batch
"""
import argparse
import json
import os
import re
import subprocess
import sys

import WDL

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
TEMPLATES = os.path.join(REPO, "inputs/templates/terra_workspaces/cohort_mode")
CONFIGS = os.path.join(TEMPLATES, "workflow_configurations")

# These modules size the Java heap as a share of the memory of the whole machine (85% by default),
# for every task that runs at the same time. This is the heap to give each task instead, in GB.
JAVA_HEAP_GB = {"ClusterBatch": 6, "GenerateBatchMetrics": 8, "MergeBatchSites": 6, "GenotypeBatch": 14,
                "CombineBatches": 6, "JoinRawCalls": 6, "SVConcordance": 14}
REFERENCE = re.compile(r"^\$\{(workspace|this)\.([\w.]+)\}$")
JINJA = re.compile(r"\{\{\s*(\w+)\.(\w+)\s*(\|\s*tojson\s*)?\}\}")


class InputError(Exception):
    pass


def load(path, default=None):
    if default is not None and not os.path.exists(path):
        return default
    with open(path) as handle:
        return json.load(handle)


def save(path, value):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".tmp", "w") as handle:
        json.dump(value, handle, indent=2)
    os.replace(path + ".tmp", path)


class State:
    def __init__(self, work_dir, resources, dockers, cohort):
        self.dir = os.path.join(work_dir, "state")
        self.evidence_dir = os.path.join(work_dir, "evidence")
        self.bundles = {"reference_resources": resources, "dockers": dockers}
        self.cohort = cohort
        self.batches = load(self.path("batches"), {})

    def path(self, name):
        return os.path.join(self.dir, name + ".json")

    def fill(self, text):
        def value(match):
            item = self.bundles[match[1]].get(match[2])
            return json.dumps(item) if match[3] else str("" if item is None else item)
        return JINJA.sub(value, text)

    def workspace(self):
        table = {}
        with open(os.path.join(TEMPLATES, "workspace.tsv.tmpl")) as handle:
            for line in handle:
                key, _, value = self.fill(line.rstrip("\n")).partition("\t")
                table[key.replace("workspace:", "")] = value or None
        table.update(load(self.path("workspace"), {}))
        return table

    def samples(self, batch, name):
        ids = self.batches[batch]
        if name == "sample_id":
            return ids
        return [load(os.path.join(self.evidence_dir, s, "outputs.json")).get(name) for s in ids]

    def this(self, batch, name):
        """Look up ${this.name}. Returns None, or a list with None in it, if a result is missing."""
        table, _, rest = name.partition(".")
        if table == "samples":
            return self.samples(batch, rest)
        if table == "sample_sets":
            return [self.this(b, rest) for b in self.batches]
        if name == ("sample_set_id" if batch else "sample_set_set_id"):
            return batch or self.cohort
        return load(self.path(f"batch.{batch}" if batch else "cohort"), {}).get(name)


def coerce(value, wdl_type):
    """Terra templates write numbers and booleans as strings; miniwdl wants real ones."""
    if isinstance(wdl_type, WDL.Type.Array):
        value = value if isinstance(value, list) else [value]
        return [coerce(v, wdl_type.item_type) for v in value]
    if isinstance(value, str):
        if isinstance(wdl_type, WDL.Type.Boolean):
            return {"true": True, "false": False}[value.lower()]
        if isinstance(wdl_type, WDL.Type.Int):
            return int(value)
        if isinstance(wdl_type, WDL.Type.Float):
            return float(value)
    return value


def build_inputs(module, workflow, state, batch, extra):
    with open(os.path.join(CONFIGS, module + ".json.tmpl")) as handle:
        template = json.loads(state.fill(handle.read()))
    types = {b.name: b.value for b in workflow.available_inputs}
    required = {b.name for b in workflow.required_inputs}
    workspace = state.workspace()
    inputs, missing = {}, []

    values = {}
    for key, value in template.items():
        match = REFERENCE.match(value) if isinstance(value, str) else None
        source = value
        if match:
            value = workspace.get(match[2]) if match[1] == "workspace" else state.this(batch, match[2])
        values[key.split(".", 1)[1]] = (value, source)
    values.update({key: (value, "--set") for key, value in extra.items()})
    if module in JAVA_HEAP_GB:
        total_gb = os.sysconf("SC_PAGE_SIZE") * os.sysconf("SC_PHYS_PAGES") / 1024 ** 3
        fraction = round(min(0.85, JAVA_HEAP_GB[module] / total_gb), 4)
        # Usually one workflow input; GenotypeBatch only has it on its tasks.
        names = [name for name in types if name.split(".")[-1] == "java_mem_fraction"]
        for name in ["java_mem_fraction"] if "java_mem_fraction" in names else names:
            values[name] = (fraction, "")

    for name, (value, source) in values.items():
        if name not in types:
            raise InputError(f"{module} has no input called {name}")
        flat = json.dumps(value)
        empty = value is None or value == [] or (isinstance(value, list) and all(v is None for v in value))
        if empty and name not in required:
            continue
        if empty or (isinstance(value, list) and "null" in re.findall(r"\bnull\b", flat)):
            missing.append(f"{name} (from {source})")
            continue
        if "gs://" in flat:
            # Benchmark call sets that 00_setup.sh leaves out; the modules skip that comparison.
            if name in required:
                missing.append(f"{name} (not downloaded)")
            continue
        inputs[f"{module}.{name}"] = coerce(value, types[name].type)
    missing += [f"{name} (required)" for name in sorted(required) if name not in values]
    if missing:
        raise InputError(f"{module} is missing inputs; has the step before it finished?\n  " + "\n  ".join(missing))
    return inputs


def output_names(module):
    """Where Terra stores an output under another name: {output: (table, name)}."""
    path = os.path.join(CONFIGS, "output_configurations", module + "Outputs.json.tmpl")
    return {k.split(".", 1)[1]: REFERENCE.match(v).groups() for k, v in load(path, {"": ""}).items() if k}


def store_outputs(module, state, batch, outputs):
    renamed = output_names(module)
    table = f"batch.{batch}" if batch else "cohort"
    updates = {"workspace": {}, table: {}}
    for key, value in outputs.items():
        name = key.split(".", 1)[1]
        kind, stored = renamed.get(name, ("this", name))
        updates["workspace" if kind == "workspace" else table][stored] = value
    for name, new in updates.items():
        if new:
            save(state.path(name), {**load(state.path(name), {}), **new})


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("module")
    parser.add_argument("--batch", help="batch ID; leave out for cohort modules")
    parser.add_argument("--set", action="append", default=[], metavar="NAME=JSON", help="replace one input")
    parser.add_argument("--dry-run", action="store_true", help="print the inputs and stop")
    args = parser.parse_args()

    env = os.environ
    state = State(env["WORK_DIR"], load(env["RESOURCES_JSON"]), load(env["DOCKERS_JSON"]),
                  env.get("COHORT_NAME") or "cohort")
    if args.batch and args.batch not in state.batches:
        sys.exit(f"Unknown batch {args.batch}; have {', '.join(state.batches)}")
    extra = {k: json.loads(v) for k, v in (item.split("=", 1) for item in args.set)}
    wdl = os.path.join(REPO, "wdl", args.module + ".wdl")
    try:
        inputs = build_inputs(args.module, WDL.load(wdl).workflow, state, args.batch, extra)
    except InputError as error:
        sys.exit(f"ERROR: {error}")
    if args.dry_run:
        print(json.dumps(inputs, indent=2))
        return

    label = f"{args.module} {args.batch or state.cohort}"
    run_dir = os.path.join(env["RUNS_DIR"], args.module, args.batch or state.cohort)
    inputs_path, result_path = os.path.join(run_dir, "inputs.json"), os.path.join(run_dir, "result.json")
    force = env.get("FORCE") == "1"
    if os.path.exists(result_path) and load(inputs_path) == inputs and not force:
        store_outputs(args.module, state, args.batch, load(result_path)["outputs"])
        print(f"{label}: already done")
        return
    if os.path.exists(result_path):
        os.remove(result_path)
    save(inputs_path, inputs)
    print(f"{label}: started, log in {run_dir}/miniwdl.log", flush=True)
    miniwdl = os.path.join(os.path.dirname(os.path.abspath(__file__)), "miniwdl_run.py")
    with open(os.path.join(run_dir, "miniwdl.log"), "w") as log:
        code = subprocess.call([sys.executable, miniwdl, "run", wdl, "-i", inputs_path, "-d", run_dir,
                                "-o", result_path + ".tmp"], stdout=log, stderr=log)
    if code:
        sys.exit(f"ERROR: {label} failed, see {run_dir}/miniwdl.log")
    os.replace(result_path + ".tmp", result_path)
    store_outputs(args.module, state, args.batch, load(result_path)["outputs"])
    print(f"{label}: done")


if __name__ == "__main__":
    main()
