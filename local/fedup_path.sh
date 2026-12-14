#!/usr/bin/env bash
# The FedUP summary by authority and first path segment (shex-to-summary fedup --granularity path) of every source of
# a local version and batch, merged into results/summaries/fedup-path-h0.nq, the summary of the fedup-path baseline.
# It summarizes the IRIs as finely as the path targets of the shapes (local/path_targets.py), so that the comparison
# of SASS with FedUP does not only measure the finer prefixes. Same layout and timings as step 4 of local/summaries.sh.
# Usage: local/fedup_path.sh <original|specialized|publisher> [batch]
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="${WORK:-$HERE/work/laptop}"
TOOL="${SHEX_TO_SUMMARY:-$HERE/../coding/comunica/external/shex-to-summary}"
SHEX_TO_SUMMARY_COMMIT="${SHEX_TO_SUMMARY_COMMIT:-934db17}"
PLACEHOLDER=urn:dataset:

version=${1:?usage: local/fedup_path.sh <original|specialized|publisher> [batch]}
batch=${2:-0}
dir=$WORK/local/$version/batch$batch
summaries=$dir/results/summaries
fail() { echo "failed: $1" >&2; exit 1; }
[ -f "$dir/endpoints.tsv" ] || fail "no $dir/endpoints.tsv: run local/endpoints.sh up $version $batch"
commit=$(git -C "$TOOL" rev-parse HEAD)
[ "$commit" = "$(git -C "$TOOL" rev-parse "$SHEX_TO_SUMMARY_COMMIT")" ] ||
  fail "$TOOL is at $commit, expected $SHEX_TO_SUMMARY_COMMIT"
[ -z "$(git -C "$TOOL" status --porcelain)" ] || fail "$TOOL has uncommitted changes"
mkdir -p "$summaries/fedup-path"

while IFS=$'\t' read -r source _ _; do
  data=$dir/qlever/$source/$source.nt
  cat > "$summaries/fedup-path/$source.manifest.json" <<EOF
{"datasets": [{"name": "$source", "endpoint": "$PLACEHOLDER$source", "shex": "unused.shex", "data": "$data"}]}
EOF
  start=$(date -Is)
  began=$(date +%s%N)
  (cd "$TOOL" && bun lib/cli.ts fedup --manifest "$summaries/fedup-path/$source.manifest.json" \
    --out "$summaries/fedup-path/$source.nq" --dataset "$source" --granularity path) \
    > "$summaries/fedup-path/$source.log" 2>&1
  status=$?
  milliseconds=$((($(date +%s%N) - began) / 1000000))
  cat > "$summaries/fedup-path/$source.timing.json" <<EOF
{"dataset": "$source", "start": "$start", "end": "$(date -Is)", "milliseconds": $milliseconds, "exit": $status,
 "data_bytes": $(stat -c %s "$data"), "quads": $(wc -l < "$summaries/fedup-path/$source.nq" 2>/dev/null || echo null),
 "shex_to_summary": "$commit", "granularity": "path"}
EOF
  [ "$status" -eq 0 ] || fail "FedUP path summary of $source, see $summaries/fedup-path/$source.log"
done < "$dir/endpoints.tsv"
sources=$(cut -f1 "$dir/endpoints.tsv")
(cd "$summaries" && LC_ALL=C sort -u $(for s in $sources; do echo "fedup-path/$s.nq"; done) > fedup-path-h0.nq &&
  sha256sum fedup-path-h0.nq > fedup-path-h0.nq.sha256) || fail "merge of the FedUP path summaries"
python3 -c 'import json,sys; print(json.dumps([json.load(open(p)) for p in sys.argv[1:]]))' \
  $(for s in $sources; do echo "$summaries/fedup-path/$s.timing.json"; done) > "$summaries/fedup-path-h0.timings.json"
echo "FedUP path summary: $summaries/fedup-path-h0.nq, $(wc -l < "$summaries/fedup-path-h0.nq") quads"
