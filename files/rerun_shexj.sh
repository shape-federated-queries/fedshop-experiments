#!/usr/bin/env bash
# After the running experiments end, rerun the pairs whose summaries failed before the shapes were also written as
# ShExJ (fedshop_node.sh): the ShExC parser of shex-to-summary does not finish on the 12 MB shapes of the producer
# sources of publisher. Run detached on the client (screen), next to the experiments:
#   1. waits for the DONE or FAILED marker of the experiments (run_experiments.sh);
#   2. sets the shapes step of each pair aside (steps/shapes.before-shexj), so that run_experiments.sh generates its
#      shapes again, with their ShExJ; its staged sources are kept;
#   3. runs run_experiments.sh on these pairs with the engines of the experiments, its log in
#      <fedshop>/logs/experiments-<name>.log and its markers in <fedshop>/status/experiments-<name>/ (name: shexj by
#      default, another for a later rerun, so that each keeps its own).
# Usage: rerun_shexj.sh <experiments.env> <pairs> [name]
set -uo pipefail
env_file=$1
pairs=$2
name=${3:-shexj}
# shellcheck source=/dev/null
source "$env_file"
: "${FEDSHOP:?}" "${MARKERS:?}"

until [ -f "$MARKERS/DONE" ] || [ -f "$MARKERS/FAILED" ]; do sleep 300; done
echo "experiments ended $(date -Is): $(ls "$MARKERS")"
# The driver that wrote the marker then releases the nodes in its exit trap (about a minute per node), which removes
# every FedShop server: a run started meanwhile loses its servers (0:publisher, 2026-12-12). Start once it has exited.
while pgrep -f "bin/run_experiments[.]sh" > /dev/null; do sleep 30; done

kept=()
for pair in $pairs; do
  dir=$FEDSHOP/local/${pair#*:}/batch${pair%%:*}
  [ -f "$dir/DONE" ] && { echo "$pair is done, left out"; continue; }
  [ -f "$dir/steps/shapes" ] && mv "$dir/steps/shapes" "$dir/steps/shapes.before-shexj"
  kept+=("$pair")
done

rerun=$FEDSHOP/experiments-$name.env
sed -e "s|^MARKERS=.*|MARKERS=$FEDSHOP/status/experiments-$name|" -e "s|^PAIRS=.*|PAIRS=\"${kept[*]}\"|" \
  "$env_file" > "$rerun"
echo "rerun of ${kept[*]} $(date -Is)"
"$FEDSHOP/bin/run_experiments.sh" "$rerun" > "$FEDSHOP/logs/experiments-$name.log" 2>&1
echo "rerun ended $(date -Is): $(ls "$FEDSHOP/status/experiments-$name")"
