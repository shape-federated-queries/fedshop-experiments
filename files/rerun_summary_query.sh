#!/usr/bin/env bash
# After the running experiments end, rerun FedUP and SASS on the pairs measured before the summary query restricted
# its graphs with VALUES (Comunica bfed7c8): their selections are the same, their times are not. The stock engine
# does not use the summary query and is not rerun. Run detached on the client (screen), next to the experiments:
#   1. waits for the DONE or FAILED marker of the experiments (run_experiments.sh);
#   2. sets the DONE of each pair aside (DONE.old-summary-query), so that run_experiments.sh takes the pair again:
#      its staged sources, shapes and inputs are kept (step files), only the benchmark runs, under a new stamp;
#   3. runs run_experiments.sh on these pairs with the engines fedup and sass, its log in
#      <fedshop>/logs/experiments-rerun.log and its markers in <fedshop>/status/experiments-rerun/.
# Before them, the pairs of SHEXJ_FIRST (0:publisher by default; 9:publisher was dropped for the ESWC deadline) are rerun whole by rerun_shexj.sh (run
# name shexj-first): the ASK reach of 9:publisher was OOM-killed before shex-to-summary 245c9ca, the servers of
# 0:publisher were removed by the release of the previous driver, and this script was the next step of the chain
# already running on the client.
# Usage: rerun_summary_query.sh <experiments.env> <pairs>
set -uo pipefail
env_file=$1
pairs=$2
# shellcheck source=/dev/null
source "$env_file"
: "${FEDSHOP:?}" "${MARKERS:?}"

until [ -f "$MARKERS/DONE" ] || [ -f "$MARKERS/FAILED" ]; do sleep 300; done
echo "experiments ended $(date -Is): $(ls "$MARKERS")"
# The driver that wrote the marker then releases the nodes in its exit trap (about a minute per node), which removes
# every FedShop server: a run started meanwhile loses its servers (0:publisher, 2026-12-12). Start once it has exited.
while pgrep -f "bin/run_experiments[.]sh" > /dev/null; do sleep 30; done

first=${SHEXJ_FIRST-0:publisher}
if [ -n "$first" ]; then
  echo "rerun of $first first $(date -Is)"
  "$FEDSHOP/bin/rerun_shexj.sh" "$env_file" "$first" shexj-first > "$FEDSHOP/logs/shexj-first-chain.log" 2>&1
fi

kept=()
for pair in $pairs; do
  dir=$FEDSHOP/local/${pair#*:}/batch${pair%%:*}
  [ -f "$dir/DONE" ] || { echo "$pair is not done, left out"; continue; }
  mv "$dir/DONE" "$dir/DONE.old-summary-query"
  kept+=("$pair")
done

rerun=$FEDSHOP/experiments-rerun.env
sed -e "s|^MARKERS=.*|MARKERS=$FEDSHOP/status/experiments-rerun|" -e "s|^PAIRS=.*|PAIRS=\"${kept[*]}\"|" \
  -e 's|^REFERENCE_ENGINES=.*|REFERENCE_ENGINES=fedup|' -e 's|^SHAPE_ENGINES=.*|SHAPE_ENGINES=sass|' \
  "$env_file" > "$rerun"
echo "rerun of ${kept[*]} $(date -Is)"
"$FEDSHOP/bin/run_experiments.sh" "$rerun" > "$FEDSHOP/logs/experiments-rerun.log" 2>&1
echo "rerun ended $(date -Is): $(ls "$FEDSHOP/status/experiments-rerun")"
