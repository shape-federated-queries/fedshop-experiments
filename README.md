# FedShop experiments

The FedShop part of the evaluation of SCOPE (Shape-Constrained Pruning of Endpoints, `sass` in the code), the
shape-based source selection, against FedUP and Comunica. This repository prepares the three versions of FedShop
(`original`, `specialized` and `publisher`, described in [`MODEL.md`](MODEL.md)), their queries and ground truth, the
shapes and summaries of their sources, and runs the engines on them.

The runs reported in the paper are in [`results/official/bench/`](results/README.md), which lists which run gives
which column of the paper. `result-analysis` extracts every number of the paper from them.

## Repositories it uses

| Repository | Role |
|------------|------|
| `large_rdf_bench_setup` (branch `shexer-lite`) | The testbed: the playbooks of the endpoint and client nodes, the shape generator, the summaries, and the runner `fedbench` with `files/run_bench.sh` |
| `comunica` (branch `sass`) | The engines: stock Comunica, FedUP, and SCOPE, built at the commit recorded in each `run.json` |
| `shex-to-summary` (branch `sass-summaries`) | The shape index, the ASK reach, and the FedUP summaries |

## FedShop 20 and 200 sources, on a cluster

The original and specialized versions of batches 0 and 9 ran on 13 nodes of a cluster, driven by Ansible from this
repository. Copy `inventory.yml.example` to `inventory.yml` and fill in the nodes, then run the steps in order:

| Step | Command |
|------|---------|
| Ansible collections | `make deps`, then `make ping` and `make check` |
| Prepare the node | `make provision` |
| Download and check FedShop200, extract its 200 sources | `make fetch`, then `make fetch-results` |
| Derive and check the specialized and publisher versions of a batch | `make reorganize BATCH=<k>`, then `make reorganize-results BATCH=<k>` |
| Set up the endpoints and the client, then run every engine on every query | `make experiments PAIRS="<k>:<version>"`, for instance `PAIRS="0:original"` |
| Fetch the results and lay them out under `results/` | `make experiments-results` |

The long steps run detached on the node: `make progress STEP=<step>` reports whether a step is done, failed or
still running.

## Path profile, on one machine

The specialized batch 0 with one shape per authority and first path segment ran on a single machine, with one
local QLever endpoint per source (Docker). The local scripts work in `work/laptop/` by default (`WORK`). The ground
truth (`local/ground_truth.py`) runs with `uv run --script`, in the environment locked in
`local/ground_truth.py.lock`.

First, the data, the queries and the ground truth of batch 0, in `work/laptop/`. The checksums are those of
`group_vars/all.yml`, and the ground truth of the original is checked against FedShop's published answers,
`gen-model.zip` of the same Zenodo record, placed in `work/laptop/published/`. The ground truth of the specialized
version is checked against that of the original under the mapping of `MODEL.md`, so the original comes first.

```sh
files/run_fetch.sh work/laptop work/laptop/status-fetch 7919872 \
  fedshop-dataset.zip=c99e56b9f0daccd15913e17676186497 fedshop-workload.txt=8dbb970d51c2f603a44810a63853a474
files/run_reorganize.sh work/laptop work/laptop/status-reorganize 4 0 4   # 4 groups, batch 0, 4 in parallel
for version in original specialized; do
  local/endpoints.sh up $version 0      # one endpoint per source
  local/shapes.sh $version 0            # the shapes of every source (sheXer)
  local/summaries.sh $version 0         # the shape index, the ASK reach and the FedUP summary
  local/queries.sh $version 0           # the queries and their ground truth
  local/endpoints.sh down
done
```

Then the path profile, in its own working folder `W`, with `B=$W/local/specialized/batch0`. It reuses the queries
and the ground truth above (`work/path-targets/rerun.sh` is the script that ran it):

```sh
L=$PWD/work/laptop/local/specialized/batch0
mkdir -p $B/inputs
for f in endpoints.json endpoints.tsv qlever; do ln -s $L/$f $B/$f; done
for f in bind.sed unbind.sed queries expected; do ln -s $L/inputs/$f $B/inputs/$f; done
local/endpoints.sh up specialized 0
python3 local/path_targets.py $B/endpoints.tsv $B/targets   # the path targets of every source
WORK=$W PROFILE=iri_regex TARGETS_DIR=$B/targets local/shapes.sh specialized 0
WORK=$W EXPERIMENT=authority/iri_regex local/summaries.sh specialized 0
WORK=$W EXPERIMENT=authority/iri_regex REFERENCE_ENGINES=stock SHAPE_ENGINES=sass-s12,sass \
  COMUNICA_COMMIT=345d97b5f5c9bb2b00c4cfc6eeaf208a16c3a595 TIMEOUT=120 REPETITIONS=1 \
  local/bench.sh specialized 0                               # SCOPE and Comunica
WORK=$W local/fedup_path.sh specialized 0                  # the FedUP summary by path
WORK=$W EXPERIMENT=authority/iri_regex REFERENCE_ENGINES=fedup-path SHAPE_ENGINES= \
  COMUNICA_COMMIT=30f930cfacef5cace4475640d46e7e18ba311182 TIMEOUT=120 REPETITIONS=1 \
  local/bench.sh specialized 0                               # FedUP with its summary by path
local/endpoints.sh down
```

Each script documents its inputs and outputs in its header. A run of `local/bench.sh` writes its report, the
settings of each engine (`run.json`, with the commits of Comunica, shex-to-summary and fedbench) and its log.

## What is versioned

Only the runs reported in the paper are versioned, in `results/official/`. The shapes generated by sheXer and the
FedUP summaries are regenerated by `local/shapes.sh` and `local/summaries.sh` (or the cluster steps) and are not
versioned; their manifests and timings are. See `.gitignore`.
