#!/usr/bin/env bash
# Generates and verifies the shapes of every source of one version of a FedShop batch on the laptop, against the
# endpoints of local/endpoints.sh, with the generator of the wall (the infra repo's script/, docs/shapes.md):
# shexer-lite, the authority family and the baseline profile, exactness verified against each endpoint.
#   local/shapes.sh <original|specialized|publisher> [batch]
# Reads work/laptop/local/<version>/batch<k>/endpoints.tsv; writes, as the wall's results/shapes-official/, into
# results/shapes-official/ of the same folder:
#   shapes.json                   the config used: the wall's shapes.json restricted to authority and baseline
#   run.json                      the commit of the generator and the config
#   <source>/                     the generator's output (manifest.json, authority/baseline.shex, ...)
#   <source>.log                  its log
#   shapes.tsv                    per source: exact, targets, generation and verification seconds
# PARALLEL sources at a time (4). Fails, naming them, if a source fails or is not exact: an inexact shape would make
# the selection of SASS unsound.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="${WORK:-$HERE/work/laptop}"
SHAPES_TOOL="${SHAPES_TOOL:-$HERE/../shape-federation-experiments/large_rdf_bench_setup/script}"
PARALLEL="${PARALLEL:-4}"
FAMILY=authority
PROFILE="${PROFILE:-baseline}"
# A folder of <source>.json targets files (of the family above) to use instead of discovering the authority targets,
# for the path targets of local/path_targets.py.
TARGETS_DIR="${TARGETS_DIR:-}"

version=${1:?usage: local/shapes.sh <original|specialized|publisher> [batch]}
batch=${2:-0}
dir=$WORK/local/$version/batch$batch
out=$dir/results/shapes-official
[ -f "$dir/endpoints.tsv" ] || { echo "no $dir/endpoints.tsv: run local/endpoints.sh up $version $batch" >&2; exit 1; }
mkdir -p "$out"

# The wall's config, restricted to one family and one profile.
python3 - "$SHAPES_TOOL/shapes.json" "$out/shapes.json" "$FAMILY" "$PROFILE" <<'EOF'
import json, sys
config = json.load(open(sys.argv[1]))
config.update(families=[sys.argv[3]], profiles=[sys.argv[4]])
json.dump(config, open(sys.argv[2], 'w'), indent=2)
EOF
commit=$(git -C "$SHAPES_TOOL" rev-parse HEAD)
if [ -n "$(git -C "$SHAPES_TOOL" status --porcelain -- .)" ]; then commit+="+uncommitted changes"; fi
python3 - "$out/run.json" "$commit" "$(date -Is)" "$out/shapes.json" <<'EOF'
import json, sys
path, commit, started, config = sys.argv[1:]
json.dump({'started': started, 'generator_commit': commit, 'config': json.load(open(config))}, open(path, 'w'), indent=2)
EOF
echo "generator at $commit"

# One source: generate and verify, then read its exactness from its manifest.
export SHAPES_TOOL out FAMILY PROFILE TARGETS_DIR
shapes_one() {
  local source=$1 url=$2
  rm -rf "${out:?}/$source"
  local given=()
  if [ -n "$TARGETS_DIR" ]; then given=(--targets "$TARGETS_DIR/$source.json"); fi
  (cd "$SHAPES_TOOL" && uv run --frozen python src/cli.py --dataset "$source" --endpoint "$url" \
    --config "$out/shapes.json" --out "$out" --families "$FAMILY" "${given[@]}") > "$out/$source.log" 2>&1
  local status=$?
  python3 - "$out/$source/manifest.json" "$source" "$status" "$FAMILY" "$PROFILE" <<'EOF'
import json, sys
path, source, status, family, profile = sys.argv[1:]
try:
    runs = [r for r in json.load(open(path))['runs'] if (r['family'], r['profile']) == (family, profile)]
except (OSError, ValueError, KeyError):
    runs = []
if status != '0' or len(runs) != 1:
    print(f'{source}\tfailed (exit {status})\t\t\t')
else:
    run = runs[0]
    print(f"{source}\t{str(run['exact']).lower()}\t{run['targets']}\t{run['generation_seconds']}\t"
          f"{run['verification_seconds']}")
EOF
}
export -f shapes_one

began=$(date +%s)
{
  printf 'source\texact\ttargets\tgeneration_seconds\tverification_seconds\n'
  cut -f1,2 "$dir/endpoints.tsv" | xargs -P "$PARALLEL" -L 1 bash -c 'shapes_one "$0" "$1"' | sort -V
} > "$out/shapes.tsv"
echo "$(($(grep -c . "$out/shapes.tsv") - 1)) sources in $(($(date +%s) - began)) s: $out/shapes.tsv"

bad=$(awk -F'\t' 'NR > 1 && $2 != "true" { print $1 " (" $2 ")" }' "$out/shapes.tsv")
if [ -n "$bad" ]; then
  echo "not exact or failed, see $out/<source>.log:" >&2
  echo "$bad" >&2
  exit 1
fi
echo "every source is exact"
