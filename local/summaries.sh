#!/usr/bin/env bash
# Builds the summaries of one version of a FedShop batch on the laptop, with the commands and in the formats of the
# wall (large_rdf_bench_setup: shape-index.yml, files/run_ask_reach.sh, files/run_fedup.sh, fedup-results.yml), so
# the same runner and report read them. In work/laptop/local/<version>/batch<k>/:
#   inputs/endpoints.json, inputs/bind.sed, inputs/unbind.sed
#       the endpoints of local/endpoints.sh, and the rewriting of their placeholders urn:dataset:<source>
#   results/shape-index-official/authority/baseline/{shape-index.ttl, shape-index-reach.ttl, shapes/, targets/}
#       the shape index of results/shapes-official (local/shapes.sh), with and without its ASK reach
#   results/shape-index-official/ask-reach/{timings.jsonl, run.json}
#   results/summaries/fedup/<source>.{nq,timing.json}, fedup-h0.nq (+ .sha256), fedup-h0.timings.json
# The summaries name every endpoint by its placeholder, as the committed summaries of the wall.
# shex-to-summary must be at the commit of the wall (SHEX_TO_SUMMARY_COMMIT).
#   local/summaries.sh <original|specialized|publisher> [batch]
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="${WORK:-$HERE/work/laptop}"
TOOL="${SHEX_TO_SUMMARY:-$HERE/../coding/comunica/external/shex-to-summary}"
# shex_to_summary_commit of large_rdf_bench_setup/group_vars/all.yml.
SHEX_TO_SUMMARY_COMMIT="${SHEX_TO_SUMMARY_COMMIT:-245c9ca7ff93dee13de8545d42254807b01f32c7}"
# reach_timeout_ms and reach_concurrency of the wall.
REACH_TIMEOUT_MS="${REACH_TIMEOUT_MS:-600000}"
REACH_CONCURRENCY="${REACH_CONCURRENCY:-16}"
PLACEHOLDER=urn:dataset:
# The family and profile of the shapes (local/shapes.sh makes baseline; the wall, files/run_experiments.sh, iri_regex).
EXPERIMENT="${EXPERIMENT:-authority/baseline}"

version=${1:?usage: local/summaries.sh <original|specialized|publisher> [batch]}
batch=${2:-0}
dir=$WORK/local/$version/batch$batch
inputs=$dir/inputs
shapes=$dir/results/shapes-official
index=$dir/results/shape-index-official
summaries=$dir/results/summaries
fail() { echo "failed: $1" >&2; exit 1; }
[ -f "$dir/endpoints.tsv" ] || fail "no $dir/endpoints.tsv: run local/endpoints.sh up $version $batch"
[ -f "$shapes/shapes.tsv" ] || fail "no $shapes/shapes.tsv: run local/shapes.sh $version $batch"
commit=$(git -C "$TOOL" rev-parse HEAD)
[ "$commit" = "$SHEX_TO_SUMMARY_COMMIT" ] || fail "$TOOL is at $commit, expected $SHEX_TO_SUMMARY_COMMIT"
[ -z "$(git -C "$TOOL" status --porcelain)" ] || fail "$TOOL has uncommitted changes"
mkdir -p "$inputs" "$index/$EXPERIMENT" "$index/ask-reach" "$summaries/fedup"

# 1. The endpoints and their placeholders (bench.yml on the wall).
cut -f2 "$dir/endpoints.tsv" | python3 -c 'import json,sys; print(json.dumps([l.strip() for l in sys.stdin], indent=4))' \
  > "$inputs/endpoints.json"
awk -F'\t' -v p="$PLACEHOLDER" '{ print "s|<" p $1 ">|<" $2 ">|g" }' "$dir/endpoints.tsv" > "$inputs/bind.sed"
awk -F'\t' -v p="$PLACEHOLDER" '{ print "s|<" $2 ">|<" p $1 ">|g" }' "$dir/endpoints.tsv" > "$inputs/unbind.sed"

# 2. The shape index (shape-index.yml).
manifest=$dir/shape-index-manifest.json
# TARGETS=0 leaves the targets out of the manifest: every shape then has an unknown target, its entities given by its
# IRI stem alone. For the path targets (local/path_targets.py), whose selectors shex-to-summary does not read.
python3 - "$dir/endpoints.tsv" "$shapes" "$EXPERIMENT" "$PLACEHOLDER" "${TARGETS:-1}" > "$manifest" <<'EOF'
import json, os, sys
endpoints, shapes, experiment, placeholder, with_targets = sys.argv[1:]
sources = [line.split('\t')[0] for line in open(endpoints) if line.strip()]
# The ShExJ of the shapes when the generation wrote it (fedshop_node.sh), since the ShExC parser of shex-to-summary
# does not finish on the largest documents; the ShExC otherwise.
def shapes_of(s):
    shexj = f'{shapes}/{s}/{experiment}.shexj'
    return shexj if os.path.exists(shexj) else f'{shapes}/{s}/{experiment}.shex'
def targets(s):
    return {'targets': f'{shapes}/{s}/{experiment}.targets.json'} if with_targets == '1' else {}
print(json.dumps({'datasets': [{'name': s, 'endpoint': placeholder + s, 'shex': shapes_of(s)} | targets(s)
                               for s in sources]}, indent=2))
EOF
rm -rf "${index:?}/$EXPERIMENT"
(cd "$TOOL" && bun lib/cli.ts shape-index --manifest "$manifest" --out "$index/$EXPERIMENT" \
  --iri "urn:sass:shape-index:$EXPERIMENT") || fail "shape index"
echo "shape index: $index/$EXPERIMENT/shape-index.ttl"

# 3. The ASK reach (files/run_ask_reach.sh): bound to the endpoints, computed, unbound.
node -e '
  const [ commit, started, endpoints, timeout, concurrency ] = process.argv.slice(1);
  console.log(JSON.stringify({ started, "shex-to-summary": commit, endpoints: require(endpoints),
    timeoutMs: Number(timeout), concurrency: Number(concurrency) }, null, 2));
' "$commit" "$(date -Is)" "$inputs/endpoints.json" "$REACH_TIMEOUT_MS" "$REACH_CONCURRENCY" > "$index/ask-reach/run.json"
bound=$dir/reach-work
rm -rf "$bound" && cp -r "$index/$EXPERIMENT" "$bound"
sed -i -f "$inputs/bind.sed" "$bound/shape-index.ttl"
cp "$bound/shape-index.ttl" "$bound/shape-index-reach.ttl"
began=$(date +%s%N)
(cd "$TOOL" && SHEX_TO_SUMMARY_TIMEOUT=$REACH_TIMEOUT_MS SHEX_TO_SUMMARY_CONCURRENCY=$REACH_CONCURRENCY \
  bun lib/cli.ts ask-reach --shape-index "$bound/shape-index-reach.ttl")
status=$?
time=$((($(date +%s%N) - began) / 1000000))
sed -f "$inputs/unbind.sed" "$bound/shape-index-reach.ttl" > "$index/$EXPERIMENT/shape-index-reach.ttl"
errors=$(grep -oE 'si:errors[^;.]*' "$index/$EXPERIMENT/shape-index-reach.ttl" | grep -oE '[0-9]+' | head -1)
printf '{"experiment": "%s", "start": %s, "time": %s, "exit": %s, "errors": %s}\n' \
  "$EXPERIMENT" "$((began / 1000000))" "$time" "$status" "${errors:-null}" > "$index/ask-reach/timings.jsonl"
rm -rf "$bound"
[ "$status" -eq 0 ] || fail "ask reach (exit $status)"
echo "ask reach: $((time / 1000)) s, ${errors:-no} failed queries"

# 4. The FedUP summary of every source (files/run_fedup.sh), merged (fedup-results.yml).
while IFS=$'\t' read -r source _ _; do
  data=$dir/qlever/$source/$source.nt
  cat > "$summaries/fedup/$source.manifest.json" <<EOF
{"datasets": [{"name": "$source", "endpoint": "$PLACEHOLDER$source", "shex": "unused.shex", "data": "$data"}]}
EOF
  start=$(date -Is)
  began=$(date +%s%N)
  (cd "$TOOL" && bun lib/cli.ts fedup --manifest "$summaries/fedup/$source.manifest.json" \
    --out "$summaries/fedup/$source.nq" --dataset "$source") > "$summaries/fedup/$source.log" 2>&1
  status=$?
  milliseconds=$((($(date +%s%N) - began) / 1000000))
  cat > "$summaries/fedup/$source.timing.json" <<EOF
{"dataset": "$source", "start": "$start", "end": "$(date -Is)", "milliseconds": $milliseconds, "exit": $status,
 "data_bytes": $(stat -c %s "$data"), "quads": $(wc -l < "$summaries/fedup/$source.nq" 2>/dev/null || echo null),
 "shex_to_summary": "$commit"}
EOF
  [ "$status" -eq 0 ] || fail "FedUP summary of $source, see $summaries/fedup/$source.log"
done < "$dir/endpoints.tsv"
sources=$(cut -f1 "$dir/endpoints.tsv")
(cd "$summaries" && LC_ALL=C sort -u $(for s in $sources; do echo "fedup/$s.nq"; done) > fedup-h0.nq &&
  sha256sum fedup-h0.nq > fedup-h0.nq.sha256) || fail "merge of the FedUP summaries"
python3 -c 'import json,sys; print(json.dumps([json.load(open(p)) for p in sys.argv[1:]]))' \
  $(for s in $sources; do echo "$summaries/fedup/$s.timing.json"; done) > "$summaries/fedup-h0.timings.json"
echo "FedUP summary: $summaries/fedup-h0.nq, $(wc -l < "$summaries/fedup-h0.nq") quads"
