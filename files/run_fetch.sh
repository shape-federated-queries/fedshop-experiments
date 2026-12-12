#!/usr/bin/env bash
# Fetch the original FedShop200 on the node, detached (started in screen by fetch.yml):
#   1. download each Zenodo file unless present, and check its MD5 against the one Zenodo publishes;
#   2. extract the 200 sources (model/dataset/vendor*.nq, ratingsite*.nq), and the producer of every product of the
#      catalogue (original/catalogue-products.tsv);
#   3. write original/manifest.tsv: per source, its kind, number, bytes, quads, distinct quads, graphs and SHA-256.
# Leaves DONE, or FAILED holding the failed step, in the marker directory.
# Usage: run_fetch.sh <fedshop dir> <marker dir> <record> <file>=<md5> ...
set -uo pipefail
dir=$1 markers=$2 record=$3
shift 3
original=$dir/original
mkdir -p "$original/sources" "$markers"
rm -f "$markers/DONE" "$markers/FAILED"
fail() { echo "failed: $1"; echo "$1" > "$markers/FAILED"; exit 1; }
echo "start $(date -Is) record=$record"

cd "$original" || fail "cd $original"
for entry in "$@"; do
  file=${entry%%=*} md5=${entry#*=}
  if [ ! -f "$file" ]; then
    curl -sSfL --retry 3 -o "$file.part" "https://zenodo.org/api/records/$record/files/$file/content" &&
      mv "$file.part" "$file" || fail "download $file"
  fi
  echo "$md5  $file" | md5sum -c --quiet || fail "md5 $file"
  echo "verified $file"
done

# The sources only: the archive also holds the per-entity catalogue files (model/tmp, 14 GB unpacked),
# which no source needs (every source carries its own copies of the catalogue entities it uses).
unzip -o -q -j fedshop-dataset.zip 'model/dataset/vendor*.nq' 'model/dataset/ratingsite*.nq' -d sources ||
  fail "unzip"
count=$(find sources -name '*.nq' | wc -l)
[ "$count" -eq 200 ] || fail "expected 200 sources, found $count"

# The producer of every product of the catalogue (model/tmp/product/Product/Product<M>.nq), which the rewriting of
# the queries needs for the products they name, and which the sources must agree with.
unzip -p fedshop-dataset.zip 'model/tmp/product/Product/Product*.nq' |
  awk -F'\t' '$2 == "<http://www4.wiwiss.fu-berlin.de/bizer/bsbm/v01/vocabulary/producer>" {
    match($1, /Product[0-9]+>$/); product = substr($1, RSTART + 7, RLENGTH - 8)
    match($3, /Producer[0-9]+>$/); producer = substr($3, RSTART + 8, RLENGTH - 9)
    print product "\t" producer }' | sort -n -u > catalogue-products.tsv || fail "catalogue products"
products=$(wc -l < catalogue-products.tsv)
[ "$products" -eq "$(cut -f1 catalogue-products.tsv | sort -u | wc -l)" ] || fail "a product with two producers"
echo "catalogue: $products products"

{
  printf 'source\tkind\tnumber\tbytes\tquads\tdistinct_quads\tgraphs\tsha256\n'
  for path in $(find sources -name '*.nq' | sort -V); do
    name=$(basename "$path" .nq)
    kind=${name%%[0-9]*}
    number=${name#"$kind"}
    quads=$(grep -c . "$path")
    distinct=$(LC_ALL=C sort -u "$path" | grep -c .)
    graphs=$(awk -F'\t' '{print $4}' "$path" | sort -u | tr -d ' .' | paste -sd,)
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "$kind" "$number" "$(stat -c %s "$path")" "$quads" \
      "$distinct" "$graphs" "$(sha256sum "$path" | cut -d' ' -f1)"
  done
} > manifest.tsv || fail "manifest"
echo "end $(date -Is) sources=$count"
touch "$markers/DONE"
