#!/usr/bin/env bash
# The queries of one version of a FedShop batch and their ground truth, in the formats of the wall: fedbench reads
# inputs/queries/<query>.sparql and checks the answers and the source selection against inputs/expected/<query>.json
# (the ground truth of the mini benchmark). In work/laptop/local/<version>/batch<k>/:
#   inputs/queries/q01-0.sparql ... q12-9.sparql   FedShop's workload (template q01..q12, instance 0..9): unchanged
#                                                   for original; for specialized and publisher, rewritten by the
#                                                   reorganizer (fedshop-reorganize queries, MODEL.md)
#   results/ground-truth/<query>.json, ground-truth.tsv, run.json
#       the answers over the union of the sources and the relevant sources of every pattern, with the placeholders
#       urn:dataset:<source> (local/ground_truth.py, with the code of the mini benchmark)
#   inputs/expected/<query>.json                    the ground truth bound to the endpoints (inputs/bind.sed)
#   results/ground-truth/published.txt (original)   the same answers as FedShop's published results
#   results/ground-truth/versions.txt (the others)  the original answers under the mapping of MODEL.md (the ground
#                                                   truth of original must be computed first)
#   local/queries.sh <original|specialized|publisher> [batch]
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="${WORK:-$HERE/work/laptop}"
MINI="${MINI:-$HERE/../mini-largerdfbench-federated-shape-experiments}"
QUERIES_TOTAL=120

version=${1:?usage: local/queries.sh <original|specialized|publisher> [batch]}
batch=${2:-0}
dir=$WORK/local/$version/batch$batch
inputs=$dir/inputs
truth=$dir/results/ground-truth
fail() { echo "failed: $1" >&2; exit 1; }
case "$version" in original | specialized | publisher) ;; *) fail "unknown version $version" ;; esac
[ -f "$inputs/bind.sed" ] || fail "no $inputs/bind.sed: run local/summaries.sh $version $batch"
[ -z "$(git -C "$MINI" status --porcelain)" ] || fail "$MINI has uncommitted changes"

# 1. The workload, split: every query follows a line "==> .../q<NN>/instance_<K>/injected.sparql <==".
rm -rf "$inputs/queries" && mkdir -p "$inputs/queries"
if [ "$version" != original ]; then
  # The groups of the offers and reviews, and the producers of the products, of every source of the batch.
  maps=()
  for n in $(seq 0 $((10 * batch + 9))); do
    for shop in vendor ratingsite; do
      maps+=(--items "$WORK/work/$version/$shop$n/items.tsv" --products "$WORK/work/$version/$shop$n/products.tsv")
    done
  done
  node "$HERE/reorganize/lib/cli.ts" queries --version "$version" --workload "$WORK/original/fedshop-workload.txt" \
    "${maps[@]}" --out "$inputs/queries" || fail "rewrite of the queries"
else
sed 's/\r$//; 1s/^\xEF\xBB\xBF//' "$WORK/original/fedshop-workload.txt" | awk -v out="$inputs/queries" '
  /^==> / {
    if (file) close(file)
    if (!match($0, /q[0-9]+\/instance_[0-9]+\//)) exit 1
    split(substr($0, RSTART, RLENGTH - 1), part, "/instance_")
    file = out "/" part[1] "-" part[2] ".sparql"
    next
  }
  file { print > file }' || fail "unexpected line in the workload"
fi
count=$(ls "$inputs/queries" | wc -l)
[ "$count" -eq "$QUERIES_TOTAL" ] || fail "$count queries, expected $QUERIES_TOTAL"

# 2. The ground truth, with placeholders.
rm -rf "$truth" && mkdir -p "$truth"
python3 - "$truth/run.json" "$(git -C "$MINI" rev-parse HEAD)" "$(date -Is)" <<'EOF'
import json, sys
path, commit, started = sys.argv[1:]
json.dump({'started': started, 'minibench_commit': commit}, open(path, 'w'), indent=2)
EOF
began=$(date +%s)
# With DISK_STORE=1 (the wall), the store is built on disk: batch 9 does not fit in memory.
store=()
if [ "${DISK_STORE:-0}" = 1 ]; then rm -rf "$dir/gt-store" && store=(--store "$dir/gt-store"); fi
# The disk store of batch 9 (1,005 sources) opens more files than the default soft limit of 1,024.
ulimit -n "$(ulimit -Hn)"
(cd "$MINI" && uv run --frozen python "$HERE/local/ground_truth.py" --endpoints "$dir/endpoints.tsv" \
  --data "$dir/qlever" --queries "$inputs/queries" --out "$truth" "${store[@]}") 2> "$truth/ground-truth.log" ||
  fail "ground truth, see $truth/ground-truth.log"
echo "ground truth of $count queries in $(($(date +%s) - began)) s: $truth/ground-truth.tsv"

if [ "$version" != original ]; then
  # The original answers under the mapping of MODEL.md.
  python3 "$HERE/local/compare_versions.py" --version "$version" \
    --original "$WORK/local/original/batch$batch/results/ground-truth" --derived "$truth" --maps "$WORK/work/$version" \
    --out "$truth/versions.txt" || fail "other answers than the original's under the mapping, see $truth/versions.txt"
else
# The same answers as FedShop's published results (gen-model.zip of the Zenodo record, in work/laptop/published).
published=$WORK/published
[ -f "$published/gen-model.zip" ] || fail "no $published/gen-model.zip (Zenodo record 7919872)"
unzip -qo "$published/gen-model.zip" "benchmark/generation/q*/instance_*/batch_$batch/results.csv" -d "$published/gen" ||
  fail "results of batch $batch in gen-model.zip"
python3 "$HERE/local/compare_published.py" --published "$published/gen/benchmark/generation" --batch "$batch" \
  --truth "$truth" --out "$truth/published.txt" || fail "other answers than FedShop's, see $truth/published.txt"
fi

# 3. Bound to the endpoints, for fedbench: in JSON, a placeholder is a string ("urn:dataset:<source>"), not an IRI
# (<urn:dataset:<source>>, which bind.sed rewrites in the summaries).
rm -rf "$inputs/expected" && mkdir -p "$inputs/expected"
awk -F'\t' '{ print "s|\"urn:dataset:" $1 "\"|\"" $2 "\"|g" }' "$dir/endpoints.tsv" > "$truth/bind-json.sed"
for file in "$truth"/q*.json; do
  sed -f "$truth/bind-json.sed" "$file" > "$inputs/expected/$(basename "$file")"
done
! grep -lq 'urn:dataset:' "$inputs/expected"/*.json || fail "placeholders left in $inputs/expected"

empty=$(awk -F'\t' 'NR > 1 && $3 == 0 { print $1 }' "$truth/ground-truth.tsv" | tr '\n' ' ')
[ -z "$empty" ] || echo "no answers, so no relevant sources to check: $empty"
