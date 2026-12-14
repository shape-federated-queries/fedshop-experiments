#!/usr/bin/env bash
# After the LargeRDFBench rerun (run_lrb_after.sh) ends, run LargeRDFBench with shapes targeting classes: the
# class_authority family (one target per class, and one per authority for the untyped subjects) with the iri_regex
# profile, whose IRI stems keep the regions. Its ASK reach is computed first, in folders of its own, since
# run_ask_reach.sh empties its output folder, then copied next to its committed shape index. The benchmark runs FedUP
# and the three stages of SASS with the protocol of the earlier runs (repetitions, timeout), a new stamp. The earlier
# bench.env is kept as bench.env.<its stamp>. Run detached on the client, in a screen named lrb-class (the health
# check watches the lrb- screens).
# Usage: run_lrb_class_after.sh <bench dir>
set -uo pipefail
bench=$1
experiment=class_authority/iri_regex

while screen -ls 2> /dev/null | grep -qE '\.(fedshop-|lrb-after)'; do sleep 300; done
echo "previous runs ended $(date -Is)"

reach_env=$bench/reach-class.env
sed -e "s|^OUT=.*|OUT=$HOME/reach-results-class|" -e "s|^MARKERS=.*|MARKERS=$HOME/reach-status-class|" \
  -e "s|^EXPERIMENTS=.*|EXPERIMENTS='$experiment'|" "$bench/reach.env" > "$reach_env"
echo "ASK reach $(date -Is):"
cat "$reach_env"
"$bench/run_ask_reach.sh" "$reach_env" > "$HOME/reach-class.log" 2>&1
if [ ! -f "$HOME/reach-status-class/DONE" ]; then
  echo "the ASK reach of $experiment failed $(date -Is), see $HOME/reach-class.log"
  exit 1
fi
cp "$HOME/reach-results-class/$experiment/shape-index-reach.ttl" "$bench/inputs/shape-index-official/$experiment/"

previous=$(sed -n 's/^STAMP=//p' "$bench/bench.env")
cp "$bench/bench.env" "$bench/bench.env.$previous"
stamp=$(date +%Y%m%dT%H%M%S)
sed -e "s|^STAMP=.*|STAMP=$stamp|" -e "s|^EXPERIMENTS=.*|EXPERIMENTS=$experiment|" \
  -e 's|^REFERENCE_ENGINES=.*|REFERENCE_ENGINES=fedup|' -e 's|^SHAPE_ENGINES=.*|SHAPE_ENGINES=sass-s1,sass-s12,sass|' \
  -e 's|^NODE_HEAP_MB=.*|NODE_HEAP_MB=12288|' -e "s|^ONLY=.*|ONLY=''|" "$bench/bench.env.$previous" > "$bench/bench.env"
echo "LargeRDFBench $stamp $(date -Is):"
cat "$bench/bench.env"
log=$HOME/bench.log
[ -f "$log" ] && cp "$log" "$HOME/bench-$previous.log"
"$bench/run_bench.sh" "$bench/bench.env" > "$log" 2>&1
echo "LargeRDFBench ended $(date -Is), log $log"
