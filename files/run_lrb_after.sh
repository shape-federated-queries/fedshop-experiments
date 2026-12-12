#!/usr/bin/env bash
# After the FedShop reruns end (rerun_summary_query.sh), rerun LargeRDFBench with FedUP and SASS on the client,
# with the summary query that restricts its graphs with VALUES (Comunica bfed7c8): every query, profile iri_regex,
# the protocol of the earlier runs (repetitions, timeout), a new stamp. The earlier runs and their settings stay:
# the bench.env of the last run is kept as bench.env.<its stamp>. The FedShop runs give the nodes back to
# LargeRDFBench when they end (fedshop_node.sh release), so its endpoints serve again. Run detached on the client,
# in a screen whose name does not start with fedshop- (it waits for those to end).
# Usage: run_lrb_after.sh <fedshop dir> <bench dir>
set -uo pipefail
fedshop=$1
bench=$2
markers=$fedshop/status/experiments-rerun

until [ -f "$markers/DONE" ] || [ -f "$markers/FAILED" ]; do sleep 300; done
echo "FedShop reruns ended $(date -Is): $(ls "$markers")"
while screen -ls 2> /dev/null | grep -q '\.fedshop-'; do sleep 60; done

previous=$(sed -n 's/^STAMP=//p' "$bench/bench.env")
cp "$bench/bench.env" "$bench/bench.env.$previous"
stamp=$(date +%Y%m%dT%H%M%S)
sed -e "s|^STAMP=.*|STAMP=$stamp|" -e "s|^EXPERIMENTS=.*|EXPERIMENTS=authority/iri_regex|" \
  -e 's|^REFERENCE_ENGINES=.*|REFERENCE_ENGINES=fedup|' -e 's|^SHAPE_ENGINES=.*|SHAPE_ENGINES=sass|' \
  -e 's|^NODE_HEAP_MB=.*|NODE_HEAP_MB=12288|' -e "s|^ONLY=.*|ONLY=''|" "$bench/bench.env.$previous" > "$bench/bench.env"
echo "LargeRDFBench $stamp $(date -Is):"
cat "$bench/bench.env"
# The log where make bench-progress and bench-results read it; the last run's is kept as bench-<its stamp>.log.
log=$HOME/bench.log
[ -f "$log" ] && cp "$log" "$HOME/bench-$previous.log"
"$bench/run_bench.sh" "$bench/bench.env" > "$log" 2>&1
echo "LargeRDFBench ended $(date -Is), log $log"
