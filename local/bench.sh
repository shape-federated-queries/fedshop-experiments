#!/usr/bin/env bash
# Runs the benchmark of one version of a FedShop batch on the laptop with the wall's own run (the infra repo's
# files/run_bench.sh, not a copy), over the endpoints of local/endpoints.sh and the inputs of local/summaries.sh and
# local/queries.sh. In work/laptop/local/<version>/batch<k>/:
#   client/                  the layout of the wall's client, made of links: runner/ (fedbench), comunica/ (at the
#                            wall's comunica_commit), inputs/ (with shape-index-official/ and summaries/ of results/),
#                            restart_endpoints.sh (local/restart_endpoints.sh: the local QLever containers)
#   client/bench.env         the variables of bench.yml
#   results/bench/<stamp>/   the run: reference/, authority/baseline/, timings.jsonl, report.json (checked against the
#                            ground truth: answers and soundness of the source selection), and run.log
# REPETITIONS (3), TIMEOUT (300 s) and NODE_HEAP_MB (4096) are lower than the wall's (10, 1200): this run checks the answers, the selection
# and the requests, which do not depend on them; its times are indicative only. ONLY (a comma-separated list of
# queries) restricts the run, for a dry run.
#   local/bench.sh <original|specialized|publisher> [batch]
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="${WORK:-$HERE/work/laptop}"
INFRA="${INFRA:-$HERE/../shape-federation-experiments/large_rdf_bench_setup}"
COMUNICA="${COMUNICA:-$HERE/../coding/comunica}"
# comunica_commit of large_rdf_bench_setup/group_vars/all.yml.
COMUNICA_COMMIT="${COMUNICA_COMMIT:-95f4d64196bff96012c39c2b169d6c66a67ce6ce}"
REPETITIONS="${REPETITIONS:-3}"
TIMEOUT="${TIMEOUT:-300}"
ONLY="${ONLY:-}"
# The heap limit of the query processes: 8192 MB on the wall's client; 4096 MB on the 14 GB laptop, so that an engine
# whose memory explodes (FedUP on specialized q01-0 reached 8.7 GB) fails on its own, recorded as its failure on the
# query, before the laptop runs out of memory. Engines that behave use about 1 GB.
NODE_HEAP_MB="${NODE_HEAP_MB:-4096}"
# The family and profile of the shapes, and the engines (those of the wall by default).
EXPERIMENT="${EXPERIMENT:-authority/baseline}"
REFERENCE_ENGINES="${REFERENCE_ENGINES:-stock,fedup,fedup-fedx}"
SHAPE_ENGINES="${SHAPE_ENGINES-sass-s1,sass-s12,sass,sass-noask,sass-fedx}"

version=${1:?usage: local/bench.sh <original|specialized|publisher> [batch]}
batch=${2:-0}
dir=$WORK/local/$version/batch$batch
client=$dir/client
fail() { echo "failed: $1" >&2; exit 1; }
for needed in inputs/endpoints.json inputs/bind.sed inputs/queries inputs/expected \
  results/shape-index-official/$EXPERIMENT/shape-index-reach.ttl results/summaries/fedup-h0.nq; do
  [ -e "$dir/$needed" ] || fail "no $dir/$needed: run local/summaries.sh and local/queries.sh"
done
commit=$(git -C "$COMUNICA" rev-parse HEAD)
[ "$commit" = "$COMUNICA_COMMIT" ] || fail "$COMUNICA is at $commit, expected $COMUNICA_COMMIT"

# When the laptop runs out of memory, the kernel kills this run (its query processes inherit the score), which
# records the failure, rather than the desktop session.
echo 1000 > /proc/$$/oom_score_adj

# The client's layout.
mkdir -p "$client"
ln -sfn "$INFRA/runner" "$client/runner"
ln -sfn "$COMUNICA" "$client/comunica"
ln -sfn "$HERE/local/restart_endpoints.sh" "$client/restart_endpoints.sh"
ln -sfn "$dir/inputs" "$client/inputs"
ln -sfn "$dir/results/shape-index-official" "$dir/inputs/shape-index-official"
ln -sfn "$dir/results/summaries" "$dir/inputs/summaries"

stamp=$(date +%Y%m%dT%H%M%S)
cat > "$client/bench.env" <<EOF
DIR=$client
RESULTS=$dir/results/bench
MARKERS=$client/status
STAMP=$stamp
EXPERIMENTS=$EXPERIMENT
REPETITIONS=$REPETITIONS
TIMEOUT=$TIMEOUT
TRACE=true
REFERENCE_ENGINES=$REFERENCE_ENGINES
SHAPE_ENGINES=$SHAPE_ENGINES
NODE_HEAP_MB=$NODE_HEAP_MB
ONLY=$ONLY
RESTART_KEY=unused
EOF
mkdir -p "$dir/results/bench/$stamp"
echo "run $stamp: $dir/results/bench/$stamp"
"$client/restart_endpoints.sh" "$dir/inputs/endpoints.json" unused || fail "the endpoints do not restart"
bash "$INFRA/files/run_bench.sh" "$client/bench.env" 2>&1 | tee "$dir/results/bench/$stamp/run.log"
