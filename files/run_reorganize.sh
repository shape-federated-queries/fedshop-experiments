#!/usr/bin/env bash
# Derive the specialized and publisher versions of one FedShop batch on the node, detached (started in screen by
# reorganize.yml), and check them (MODEL.md):
#   1. reorganize every original source of the batch into work/<version>/<source>/ with fedshop-reorganize, PARALLEL
#      sources at a time; a source already done (its DONE file) is kept, since its output does not depend on the
#      batch, unless work/VERSION shows another version of the code or another number of groups;
#   2. assemble batches/<version>/batch<k>/<target>.nq: per target source, the outputs of the sources of the batch,
#      sorted and deduplicated (LC_ALL=C sort -u, so the files are byte-reproducible); batches/original/batch<k>/
#      links the original sources of the batch;
#   3. check the invariants (the specialized union without the group segment is the original union; the publisher
#      union is the specialized union with canonical IRIs and without owl:sameAs) and the groups (every offer and
#      review of a shard of group g is for a product of a producer P with P mod K = g, and producers-g<g> only
#      hosts the producers of group g and their products);
#   4. write batches/manifest-batch<k>.tsv (version, source, quads, SHA-256) and batches/check-batch<k>.json.
# Leaves DONE, or FAILED holding the failed step, in the marker directory.
# Usage: run_reorganize.sh <fedshop dir> <marker dir> <groups> <batch> <parallel>
set -uo pipefail
dir=$1 markers=$2 groups=$3 batch=$4 parallel=$5
tool=$dir/reorganize
original=$dir/original/sources
work=$dir/work
batches=$dir/batches
mkdir -p "$markers" "$work" "$batches"
rm -f "$markers/DONE" "$markers/FAILED"
fail() { echo "failed: $1"; echo "$1" > "$markers/FAILED"; exit 1; }
echo "start $(date -Is) groups=$groups batch=$batch $(tr '\n' ' ' < "$tool/COMMIT" 2>/dev/null)"
# The outputs of the sources are reused only if they were made by the same code with the same number of groups.
version="$(cat "$tool/COMMIT" 2>/dev/null) groups=$groups"
if [ "$(cat "$work/VERSION" 2>/dev/null)" != "$version" ]; then
  echo "new code or groups: the outputs of the sources are made again"
  rm -rf "$work" && mkdir -p "$work" && echo "$version" > "$work/VERSION"
fi

# The sources of batch k: vendor0..vendor(10k+9) and ratingsite0..ratingsite(10k+9) (FedShop's batches).
last=$((10 * batch + 9))
sources=()
for n in $(seq 0 "$last"); do sources+=("vendor$n" "ratingsite$n"); done

# 1. Reorganize each source, for both versions.
export tool original work groups
reorganize_one() {
  local version=$1 source=$2 out=$work/$1/$2
  [ -f "$out/DONE" ] && return 0
  rm -rf "$out"
  node "$tool/lib/cli.ts" source --version "$version" --source "$original/$source.nq" --groups "$groups" \
    --out "$out" && touch "$out/DONE" && echo "reorganized $version $source"
}
export -f reorganize_one
began=$(date +%s)
printf '%s\n' "${sources[@]}" | sed 's/^/specialized /; p; s/^specialized /publisher /' |
  xargs -P "$parallel" -L 1 bash -c 'reorganize_one "$0" "$1"' || fail "reorganize"
echo "reorganized ${#sources[@]} sources in $(( $(date +%s) - began )) s"

# 2. Assemble the batch.
for version in specialized publisher; do
  target=$batches/$version/batch$batch
  rm -rf "$target" && mkdir -p "$target"
  for name in $(for s in "${sources[@]}"; do ls "$work/$version/$s"; done | grep '\.nq$' | sort -u); do
    for s in "${sources[@]}"; do
      if [ -f "$work/$version/$s/$name" ]; then cat "$work/$version/$s/$name"; fi
    done | LC_ALL=C sort -u > "$target/$name" || fail "assemble $version $name"
  done
  echo "assembled $version batch$batch: $(ls "$target" | wc -l) sources"
done
rm -rf "$batches/original/batch$batch" && mkdir -p "$batches/original/batch$batch"
for s in "${sources[@]}"; do ln -s "$original/$s.nq" "$batches/original/batch$batch/$s.nq"; done

# 3. Check.
triples() { node "$tool/lib/cli.ts" triples "$@" | LC_ALL=C sort -u -S 2G --parallel=4; }
tmp=$work/check-batch$batch
mkdir -p "$tmp"
products=()
for s in "${sources[@]}"; do products+=(--products "$work/publisher/$s/products.tsv"); done
triples --mapping none "$batches/original/batch$batch"/*.nq > "$tmp/original.nt" || fail "triples original"
triples --mapping unshard "$batches/specialized/batch$batch"/*.nq > "$tmp/specialized.nt" || fail "triples specialized"
triples --mapping publish "${products[@]}" "$batches/specialized/batch$batch"/*.nq > "$tmp/published.nt" ||
  fail "triples published"
triples --mapping none "$batches/publisher/batch$batch"/*.nq > "$tmp/publisher.nt" || fail "triples publisher"
cmp -s "$tmp/original.nt" "$tmp/specialized.nt" && specialized=true || specialized=false
cmp -s "$tmp/published.nt" "$tmp/publisher.nt" && publisher=true || publisher=false
# Every offer (bsbm:product) and review (bsbm:reviewFor) of a shard is for a product of a producer of its group.
misplaced=$(for f in "$batches/publisher/batch$batch"/*-g*.nq; do
  g=${f##*-g}; g=${g%.nq}
  awk -v g="$g" -v k="$groups" '$2 ~ /vocabulary\/(product|reviewFor)>$/ {
    if (match($3, /producer[0-9]+\.fr/)) { p = substr($3, RSTART + 8, RLENGTH - 11); if (p % k != g) n++ } else n++ }
    END { print n + 0 }' "$f"
done | awk '{ s += $1 } END { print s + 0 }')
# Every entity hosted by producers-g<g> is a producer of group g or one of its products.
misplaced=$((misplaced + $(for f in "$batches/publisher/batch$batch"/producers-g*.nq; do
  g=${f##*-g}; g=${g%.nq}
  awk -v g="$g" -v k="$groups" '{ if (match($1, /producer[0-9]+\.fr/)) { p = substr($1, RSTART + 8, RLENGTH - 11);
    if (p % k != g) n++ } else n++ } END { print n + 0 }' "$f"
done | awk '{ s += $1 } END { print s + 0 }')))
printf '{"batch": %s, "groups": %s, "original_triples": %s, "publisher_triples": %s, "specialized_invariant": %s, "publisher_invariant": %s, "misplaced_items": %s}\n' \
  "$batch" "$groups" "$(wc -l < "$tmp/original.nt")" "$(wc -l < "$tmp/publisher.nt")" "$specialized" "$publisher" \
  "$misplaced" > "$batches/check-batch$batch.json"
cat "$batches/check-batch$batch.json"
rm -rf "$tmp"

# 4. The manifest.
{
  printf 'version\tsource\tquads\tsha256\n'
  for version in original specialized publisher; do
    for f in $(ls "$batches/$version/batch$batch" | sort -V); do
      path=$batches/$version/batch$batch/$f
      printf '%s\t%s\t%s\t%s\n' "$version" "${f%.nq}" "$(grep -c . "$path")" "$(sha256sum < "$path" | cut -d' ' -f1)"
    done
  done
} > "$batches/manifest-batch$batch.tsv" || fail "manifest"

echo "end $(date -Is)"
[ "$specialized" = true ] && [ "$publisher" = true ] && [ "$misplaced" -eq 0 ] || fail "check"
touch "$markers/DONE"
