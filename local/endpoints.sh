#!/usr/bin/env bash
# Serves the sources of one version of a FedShop batch on the laptop, one QLever endpoint per source, to check the
# engines locally before the wall (the pattern and the image of the mini LargeRDFBench, scripts/endpoints.sh).
#   local/endpoints.sh up <version> [batch]   index (if needed) and serve every source, check them, write the list
#   local/endpoints.sh down                   stop and remove every local FedShop endpoint
# The sources of batch k: original, vendor0..vendor(10k+9) and ratingsite0..ratingsite(10k+9) of
# work/laptop/original/sources/ (make fetch, run locally); specialized and publisher, work/laptop/batches/<version>/
# batch<k>/*.nq (run_reorganize.sh, run locally). QLever has no named graphs: the graph of every quad is dropped.
# Every source is served on its own port from PORT (9001), in the order of the source names, and must answer with as
# many triples as its distinct triples. Writes work/laptop/local/<version>/batch<k>/endpoints.json (the URLs, for
# fedbench) and endpoints.tsv (source, URL, triples).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE="adfreiburg/qlever@sha256:3d3959f9cd97ca70a5b878ba647c4671a059597db2472bc1850f3ada99124bf5"
WORK="${WORK:-$HERE/work/laptop}"
PORT="${PORT:-9001}"
# The memory limit of every server: batch 0 sources hold at most a few hundred thousand triples.
MEMORY="${MEMORY:-1G}"
LABEL=fedshop-local

# The source files of a version of a batch, one per line, in the order of their names.
sources() {
  local version=$1 batch=$2
  if [ "$version" = original ]; then
    for n in $(seq 0 $((10 * batch + 9))); do
      echo "$WORK/original/sources/vendor$n.nq"
      echo "$WORK/original/sources/ratingsite$n.nq"
    done | sort -V
  else
    ls "$WORK/batches/$version/batch$batch"/*.nq | sort -V
  fi
}

query() {
  curl -sf "$1" --data-urlencode "query=$2" -H 'Accept: application/sparql-results+json'
}

up() {
  local version=$1 batch=${2:-0}
  case "$version" in original | specialized | publisher) ;; *) echo "unknown version $version" >&2; exit 2 ;; esac
  local out=$WORK/local/$version/batch$batch
  mkdir -p "$out/qlever"
  down
  local port=$PORT
  local -a names=() ports=() expected=()
  while read -r file; do
    [ -f "$file" ] || { echo "missing source $file" >&2; exit 1; }
    local name dir
    name=$(basename "$file" .nq)
    dir=$out/qlever/$name
    mkdir -p "$dir"
    if [ ! -f "$dir/$name.index.spo" ] || [ "$file" -nt "$dir/$name.index.spo" ]; then
      rm -f "$dir/$name".*
      # The triples of the quads: the graph, the last term of every line, is dropped. FedShop writes every
      # xsd:dateTime without its time ("2008-04-11"), which is no valid xsd:dateTime: comparing it is an error, and
      # FILTER drops it (q10 then has no answers). Virtuoso, which computed FedShop's published results, reads it as
      # midnight (its results show 2007-03-22T00:00:00); the time is added so, and every published answer of batch 0
      # is then found (results/ground-truth/published.txt).
      sed -E 's/[[:space:]]+<[^>[:space:]]*>[[:space:]]*\.[[:space:]]*$/ ./;
        s/"([0-9]{4}-[0-9]{2}-[0-9]{2})"\^\^<http:\/\/www\.w3\.org\/2001\/XMLSchema#dateTime>/"\1T00:00:00"^^<http:\/\/www.w3.org\/2001\/XMLSchema#dateTime>/g' \
        "$file" > "$dir/$name.nt"
      docker run --rm -u "$(id -u):$(id -g)" -v "$dir:/data" -w /data --entrypoint qlever-index "$IMAGE" \
        -i "$name" -f "$name.nt" -F nt -m 1G -p false >"$dir/index.log" 2>&1
    fi
    names+=("$name") ports+=("$port") expected+=("$(LC_ALL=C sort -u "$dir/$name.nt" | grep -c .)")
    # --oom-score-adj: when the laptop runs out of memory (the servers grow during the queries, 80 to 105 of them),
    # the kernel kills a server, which the run records as a failure, rather than the desktop session.
    docker run -d --name "fedshop-$name" --label "$LABEL" --oom-score-adj 1000 -u "$(id -u):$(id -g)" -v "$dir:/data" -w /data \
      -p "$port:$port" --entrypoint qlever-server "$IMAGE" -i "$name" -p "$port" -m "$MEMORY" -c 0B -k 0 -s 60s \
      >/dev/null
    port=$((port + 1))
  done < <(sources "$version" "$batch")

  : > "$out/endpoints.tsv"
  local i url count
  for i in "${!names[@]}"; do
    url="http://localhost:${ports[$i]}/sparql"
    for _ in $(seq 60); do
      query "$url" 'ASK { ?s ?p ?o }' >/dev/null && break
      sleep 1
    done
    query "$url" 'ASK { ?s ?p ?o }' >/dev/null ||
      { echo "${names[$i]} did not start, see: docker logs fedshop-${names[$i]}" >&2; exit 1; }
    count=$(query "$url" 'SELECT (COUNT(*) AS ?n) WHERE { ?s ?p ?o }' |
      python3 -c 'import json,sys; print(json.load(sys.stdin)["results"]["bindings"][0]["n"]["value"])')
    [ "$count" -eq "${expected[$i]}" ] ||
      { echo "${names[$i]} serves $count triples, its file has ${expected[$i]}" >&2; exit 1; }
    printf '%s\t%s\t%s\n' "${names[$i]}" "$url" "$count" >> "$out/endpoints.tsv"
    echo "${names[$i]} $url $count triples"
  done
  cut -f2 "$out/endpoints.tsv" | python3 -c 'import json,sys; print(json.dumps([l.strip() for l in sys.stdin], indent=2))' \
    > "$out/endpoints.json"
  echo "${#names[@]} endpoints: $out/endpoints.json"
}

down() {
  local ids
  ids=$(docker ps -aq --filter "label=$LABEL")
  if [ -n "$ids" ]; then docker rm -f $ids >/dev/null; fi
}

case "${1:-}" in
  up) shift; up "$@" ;;
  down) down ;;
  *) echo "usage: $0 up <original|specialized|publisher> [batch] | down" >&2; exit 2 ;;
esac
