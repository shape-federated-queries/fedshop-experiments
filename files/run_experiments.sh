#!/usr/bin/env bash
# Run the FedShop experiments on the wall, detached (started in screen by experiments.yml on the client): for every
# (batch, version) of PAIRS, in order,
#   0. the versions of the batch (run_reorganize.sh), if they are not derived yet;
#   1. its sources dealt to the endpoint nodes in the natural order of their names (source i to node i mod N, on port
#      9001 + i div N), staged (fetched from the client's HTTP server, checked, indexed) and served, one QLever
#      server per source: <dir>/endpoints.tsv (source, URL, triples);
#   2. the shapes of every source (family authority, profile PROFILE), generated and verified on its node:
#      <dir>/results/shapes-official/ (as local/shapes.sh writes it); every shape must be exact, but those of the
#      producer sources of publisher, written unverified (fedshop_node.sh);
#   3. the N-Triples of every source on the client (<dir>/qlever/<source>/<source>.nt), then local/summaries.sh (the
#      shape index, its ASK reach, the FedUP summary) and local/queries.sh (the queries and their ground truth,
#      checked against FedShop's published answers for original and against the original's under the mapping for
#      the others);
#   4. the benchmark with the wall's run_bench.sh (large_rdf_bench_setup), over these endpoints:
#      <dir>/results/bench/<stamp>/.
# <dir> is <fedshop dir>/local/<version>/batch<k>, the layout of local/*.sh. A (batch, version) is done once its DONE
# file exists, and every step of it once its step file exists, so the run resumes where it stopped. A failed
# (batch, version) is recorded and the run goes on with the next; the original of a batch must succeed before its
# other versions, whose ground truth is checked against it. In the end the nodes go back to LargeRDFBench, and the
# run leaves DONE, or FAILED holding the failed pairs, in the marker directory.
# Usage: run_experiments.sh <experiments.env>
set -uo pipefail
# shellcheck source=/dev/null
source "$1"
: "${FEDSHOP:?}" "${MARKERS:?}" "${PAIRS:?}" "${NODES:?}" "${NODE_KEY:?}" "${CLIENT_IP:?}" "${HTTP_PORT:?}"
: "${BENCH:?}" "${MINI:?}" "${PROFILE:?}" "${REPETITIONS:?}" "${TIMEOUT:?}" "${NODE_HEAP_MB:?}"
: "${REFERENCE_ENGINES:?}" "${SHAPE_ENGINES:?}" "${PRODUCER_GROUPS:?}" "${PARALLEL:?}"
export MINI WORK=$FEDSHOP SHEX_TO_SUMMARY=$BENCH/comunica/external/shex-to-summary EXPERIMENT=authority/$PROFILE DISK_STORE=1
# uv, and a python3 of uv's Python 3.11 before the node's 3.8 (local/*.py use 3.9 annotations).
export PATH=$FEDSHOP/bin/python:$HOME/.local/bin:$PATH
# The mini benchmark's environment is installed by experiments.yml without pyrudof: uv run must not sync it.
export UV_NO_SYNC=1
read -r -a nodes <<< "$NODES"
mkdir -p "$MARKERS"
rm -f "$MARKERS/DONE" "$MARKERS/FAILED"
echo "start $(date -Is) pairs=$PAIRS nodes=${#nodes[@]} profile=$PROFILE repetitions=$REPETITIONS timeout=$TIMEOUT"

# The source files, to the nodes: an HTTP server on the client's wall address, for the whole run.
python3 -m http.server --bind "$CLIENT_IP" --directory "$FEDSHOP/batches" "$HTTP_PORT" > "$FEDSHOP/logs/http.log" 2>&1 &
http=$!
on_node() { ssh -i "$NODE_KEY" -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new \
  -o ConnectTimeout=30 -o ServerAliveInterval=60 "$@"; }
finish() {
  for node in "${nodes[@]}"; do on_node "$node" release < /dev/null || echo "release of $node failed"; done
  kill "$http" 2> /dev/null
}
trap finish EXIT

failed_pairs=()
pair_failed() { echo "failed: $pair: $1"; failed_pairs+=("$pair"); }

# Runs a command on every node at once, the input of node i in <prefix>.<i>.in if it exists, its output in
# <prefix>.<i>.out; fails if any node fails.
on_nodes() {
  local prefix=$1 i failed=0
  shift
  local -a pids=()
  for i in "${!nodes[@]}"; do
    local input=/dev/null
    [ -f "$prefix.$i.in" ] && input=$prefix.$i.in
    on_node "${nodes[$i]}" "$@" < "$input" > "$prefix.$i.out" 2> "$prefix.$i.err" &
    pids+=("$!")
  done
  for i in "${!pids[@]}"; do
    if ! wait "${pids[$i]}"; then
      echo "node ${nodes[$i]}: $(tail -3 "$prefix.$i.err" | tr '\n' ' ')"
      failed=1
    fi
  done
  return "$failed"
}

for pair in $PAIRS; do
  batch=${pair%%:*}
  version=${pair#*:}
  dir=$FEDSHOP/local/$version/batch$batch
  steps=$dir/steps
  mkdir -p "$steps"
  if [ -f "$dir/DONE" ]; then echo "$pair: done before"; continue; fi
  if [ "$version" != original ] && [ ! -f "$FEDSHOP/local/original/batch$batch/DONE" ]; then
    pair_failed "the original of batch $batch is not done"
    continue
  fi
  echo "== $pair $(date -Is)"

  # 0. The versions of the batch; if they are not derived, once no derivation started by make reorganize runs any
  # more (it may be deriving this batch).
  manifest=$FEDSHOP/batches/manifest-batch$batch.tsv
  if [ ! -f "$manifest" ]; then
    while screen -ls 2> /dev/null | grep -q '\.fedshop-reorganize'; do sleep 60; done
  fi
  if [ ! -f "$manifest" ]; then
    echo "deriving the versions of batch $batch"
    "$FEDSHOP/bin/run_reorganize.sh" "$FEDSHOP" "$FEDSHOP/status/reorganize-batch$batch" "$PRODUCER_GROUPS" "$batch" \
      "$PARALLEL" > "$FEDSHOP/logs/reorganize-batch$batch.log" 2>&1 || { pair_failed "reorganize"; continue; }
  fi

  # 1. Deal, stage and serve the sources.
  work=$dir/node-io
  rm -rf "$work" && mkdir -p "$work"
  awk -F'\t' -v v="$version" '$1 == v { print $2 "\t" $4 }' "$manifest" | sort -V > "$work/sources.tsv"
  count=$(grep -c . "$work/sources.tsv")
  [ "$count" -gt 0 ] || { pair_failed "no sources in $manifest"; continue; }
  awk -F'\t' -v n="${#nodes[@]}" -v w="$work" \
    '{ i = NR - 1; printf "%s\t%s\t%d\n", $1, $2, 9001 + int(i / n) > (w "/stage." (i % n) ".in") }' \
    "$work/sources.tsv"
  if [ ! -f "$steps/staged" ]; then
    on_nodes "$work/stage" stage "$version" "$batch" "http://$CLIENT_IP:$HTTP_PORT" || { pair_failed "stage"; continue; }
    touch "$steps/staged"
  fi
  on_nodes "$work/serve" serve "$version" "$batch" || { pair_failed "serve"; continue; }
  cat "$work"/serve.*.out | sort -V > "$dir/endpoints.tsv"
  [ "$(grep -c . "$dir/endpoints.tsv")" -eq "$count" ] || { pair_failed "$(grep -c . "$dir/endpoints.tsv") of $count served"; continue; }
  cut -f2 "$dir/endpoints.tsv" | python3 -c 'import json,sys; print(json.dumps([l.strip() for l in sys.stdin], indent=2))' \
    > "$dir/endpoints.json"
  echo "$count sources served on ${#nodes[@]} nodes"

  # 2. The shapes, on the nodes.
  shapes=$dir/results/shapes-official
  if [ ! -f "$steps/shapes" ]; then
    began=$(date +%s)
    on_nodes "$work/shapes" shapes "$version" "$batch" "$PROFILE" || { pair_failed "shapes"; continue; }
    rm -rf "$shapes" && mkdir -p "$shapes"
    for i in "${!nodes[@]}"; do
      on_node "${nodes[$i]}" pack "$version" "$batch" < /dev/null | tar xzf - -C "$work" --one-top-level="packed.$i" ||
        { pair_failed "pack of ${nodes[$i]}"; continue 2; }
      cp -r "$work/packed.$i/shapes/." "$shapes/"
    done
    {
      printf 'source\texact\ttargets\tgeneration_seconds\tverification_seconds\n'
      cat "$work"/shapes.*.out | sort -V
    } > "$shapes/shapes.tsv"
    printf '{"started": "%s", "seconds": %s, "nodes": %s, "image": "%s"}\n' "$(date -Is -d "@$began")" \
      "$(($(date +%s) - began))" "${#nodes[@]}" "$(cat "$work/packed.0/shapes/image")" > "$shapes/run.json"
    # Every shape exact, but those of the producer sources of publisher, written unverified (fedshop_node.sh).
    bad=$(awk -F'\t' 'NR > 1 && $2 != "true" && !($2 == "unverified" && $1 ~ /^producers-g[0-9]$/) { print $1 " (" $2 ")" }' \
      "$shapes/shapes.tsv" | tr '\n' ' ')
    [ "$(($(grep -c . "$shapes/shapes.tsv") - 1))" -eq "$count" ] || { pair_failed "shapes of some sources missing"; continue; }
    [ -z "$bad" ] || { pair_failed "shapes not exact or failed: $bad"; continue; }
    touch "$steps/shapes"
    echo "shapes of $count sources, all exact (but $(grep -c $'\tunverified\t' "$shapes/shapes.tsv") unverified), in $(($(date +%s) - began)) s"
  fi

  # 3. The N-Triples, the summaries, the queries and the ground truth, on the client.
  if [ ! -f "$steps/inputs" ]; then
    while IFS=$'\t' read -r source _; do
      mkdir -p "$dir/qlever/$source"
      sed -E -f "$FEDSHOP/bin/to_nt.sed" "$FEDSHOP/batches/$version/batch$batch/$source.nq" > "$dir/qlever/$source/$source.nt" ||
        { pair_failed "N-Triples of $source"; continue 2; }
    done < "$work/sources.tsv"
    bash "$FEDSHOP/local/summaries.sh" "$version" "$batch" > "$dir/summaries.log" 2>&1 ||
      { pair_failed "summaries, see $dir/summaries.log"; continue; }
    bash "$FEDSHOP/local/queries.sh" "$version" "$batch" > "$dir/queries.log" 2>&1 ||
      { pair_failed "queries, see $dir/queries.log"; continue; }
    rm -rf "$dir/gt-store"
    touch "$steps/inputs"
    echo "inputs ready: $(tail -1 "$dir/summaries.log"); $(grep -c . "$dir/results/ground-truth/ground-truth.tsv") ground-truth rows"
  fi

  # 4. The benchmark, with the layout of the client of large_rdf_bench_setup (as local/bench.sh builds it).
  client=$dir/client
  mkdir -p "$client"
  ln -sfn "$BENCH/runner" "$client/runner"
  ln -sfn "$BENCH/comunica" "$client/comunica"
  ln -sfn "$FEDSHOP/bin/restart_endpoints.sh" "$client/restart_endpoints.sh"
  ln -sfn "$dir/inputs" "$client/inputs"
  ln -sfn "$dir/results/shape-index-official" "$dir/inputs/shape-index-official"
  ln -sfn "$dir/results/summaries" "$dir/inputs/summaries"
  # The endpoints of this run (the inputs may hold those of an earlier run of the same pair).
  cp "$dir/endpoints.json" "$dir/inputs/endpoints.json"
  stamp=$(date +%Y%m%dT%H%M%S)
  cat > "$client/bench.env" <<EOF
DIR=$client
RESULTS=$dir/results/bench
MARKERS=$client/status
STAMP=$stamp
EXPERIMENTS=authority/$PROFILE
REPETITIONS=$REPETITIONS
TIMEOUT=$TIMEOUT
TRACE=true
REFERENCE_ENGINES=$REFERENCE_ENGINES
SHAPE_ENGINES=$SHAPE_ENGINES
NODE_HEAP_MB=$NODE_HEAP_MB
ONLY=${ONLY:-}
RESTART_KEY=$NODE_KEY
EOF
  mkdir -p "$dir/results/bench/$stamp"
  "$client/restart_endpoints.sh" "$dir/inputs/endpoints.json" "$NODE_KEY" || { pair_failed "the endpoints do not restart"; continue; }
  echo "benchmark $stamp: $dir/results/bench/$stamp"
  bash "$BENCH/run_bench.sh" "$client/bench.env" > "$dir/results/bench/$stamp/run.log" 2>&1
  tail -12 "$dir/results/bench/$stamp/run.log"
  if [ -f "$client/status/DONE" ]; then
    # A dry run (ONLY) leaves the pair to do; its steps before the benchmark are kept.
    if [ -z "${ONLY:-}" ]; then touch "$dir/DONE"; fi
  else
    pair_failed "benchmark: $(cat "$client/status/FAILED" 2>/dev/null) failed steps"
  fi
done

echo "end $(date -Is) failed=${failed_pairs[*]:-none}"
if [ "${#failed_pairs[@]}" -eq 0 ]; then touch "$MARKERS/DONE"; else echo "${failed_pairs[*]}" > "$MARKERS/FAILED"; fi
