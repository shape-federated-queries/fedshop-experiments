#!/usr/bin/env bash
# The FedShop side of an endpoint node of the wall: it serves the sources the client deals to it, one QLever server
# per source, and generates their shapes. The client runs it over SSH with a key that can run nothing else
# (experiments.yml authorizes it with a forced command), so the command comes from SSH_ORIGINAL_COMMAND, or from the
# arguments when run by hand. Every argument is checked against a strict pattern before it is used.
#   stage <version> <batch> <base URL>   (stdin: source TAB sha256 TAB port, one line per source dealt to this node)
#       fetch each source's N-Quads from the client (<base URL>/<version>/batch<k>/<source>.nq), check its SHA-256,
#       make its N-Triples (to_nt.sed) and its QLever index, and record its distinct triples; a source already
#       indexed from the same SHA-256 is kept
#   serve <version> <batch>
#       stop the LargeRDFBench container of the node (kept, with its index) and every FedShop server, start the
#       servers of the staged sources, check each answers with as many triples as it holds, and print
#       source TAB URL TAB triples per source
#   restart
#       restart every FedShop server at once (run_bench.sh does it before every engine and query); the client then
#       waits until each answers
#   shapes <version> <batch> <profile>
#       generate and verify the shapes of the authority family and the profile for every served source, against its
#       server, with the node's shape generator; print source TAB exact TAB targets TAB generation s TAB verification s
#   pack <version> <batch>
#       write the shapes of the batch as a tar.gz to stdout
#   release
#       remove every FedShop server and start the LargeRDFBench container again
set -uo pipefail

ROOT=$HOME/fedshop-node
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The QLever of the LargeRDFBench endpoints, pinned to the digest its nodes run.
IMAGE=adfreiburg/qlever@sha256:7f26dc0ba0f2573144deb414f46a1d5501599dbe58313e4fb1968db30b1d6445
# The shape generator of large_rdf_bench_setup (script/), built by experiments.yml from its current code: the image
# the LargeRDFBench shapes were made with (shape-gen) is older, and its iri_regex profile ran out of memory (15 GB) on
# sources the current code handles in under 1 GB.
SHAPES_IMAGE=shape-gen-fedshop
LABEL=fedshop
# qlever-server: at most 6 GB per server, a ceiling and not a reservation (an idle server holds little): with 1 GB,
# QLever refused subqueries of q05 ("Tried to allocate 204.8 MB, but only 199 MB were available"), an error of the
# endpoint setup and not of the engine. No cache and the timeout of the LargeRDFBench experiment mode, so that every
# run is evaluated cold and the engine's timeout (120 s) comes first.
SERVER_OPTIONS=(-m 6G -c 0B -k 0 -s 1800s)
SHAPES_PARALLEL=2

fail() { echo "fedshop_node: $1" >&2; exit 1; }
if [ -n "${SSH_ORIGINAL_COMMAND:-}" ]; then
  # shellcheck disable=SC2206  # the command is split on spaces, then every word is checked
  set -- $SSH_ORIGINAL_COMMAND
fi
command=${1:-}
shift || true

check() { [[ $2 =~ $3 ]] || fail "bad $1: $2"; }
version_batch() {
  check version "${1:-}" '^(original|specialized|publisher)$'
  check batch "${2:-}" '^[0-9]$'
  DIR=$ROOT/$1/batch$2
}
SOURCE='^(vendor|ratingsite)[0-9]{1,3}(-g[0-9])?$|^catalog$|^producers-g[0-9]$'
address() { ip -4 -o addr show | awk '$4 ~ /^10\./ { split($4, a, "/"); print a[1]; exit }'; }
query() { curl -sf -m 30 "$1" --data-urlencode "query=$2" -H 'Accept: application/sparql-results+json'; }
lrb_containers() { docker ps -a --format '{{.Names}}' | grep -E '^qlever-' | grep -vE '^qlever-index-'; }
remove_servers() {
  local ids
  ids=$(docker ps -aq --filter "label=$LABEL")
  if [ -n "$ids" ]; then docker rm -f $ids > /dev/null; fi
}

stage() {
  version_batch "$1" "$2"
  check "base URL" "${3:-}" '^http://10\.[0-9.]+:[0-9]+$'
  local base=$3 source sha port
  mkdir -p "$DIR"
  : > "$DIR/assign.tsv.new"
  while IFS=$'\t' read -r source sha port; do
    check source "$source" "$SOURCE"
    check sha256 "$sha" '^[0-9a-f]{64}$'
    check port "$port" '^9[0-9]{3}$'
    printf '%s\t%s\t%s\n' "$source" "$sha" "$port" >> "$DIR/assign.tsv.new"
  done
  mv "$DIR/assign.tsv.new" "$DIR/assign.tsv"
  while IFS=$'\t' read -r source sha port; do
    local dir=$DIR/$source
    if [ "$(cat "$dir/sha256" 2>/dev/null)" = "$sha" ] && [ -f "$dir/$source.index.spo" ]; then
      echo "kept $source"
      continue
    fi
    rm -rf "$dir" && mkdir -p "$dir"
    curl -sf -o "$dir/$source.nq" "$base/$1/batch$2/$source.nq" || fail "download of $source"
    [ "$(sha256sum "$dir/$source.nq" | cut -d' ' -f1)" = "$sha" ] || fail "SHA-256 of $source"
    sed -E -f "$HERE/to_nt.sed" "$dir/$source.nq" > "$dir/$source.nt" || fail "N-Triples of $source"
    rm "$dir/$source.nq"
    LC_ALL=C sort -u "$dir/$source.nt" | grep -c . > "$dir/triples"
    docker run --rm -u "$(id -u):$(id -g)" -v "$dir:/data" -w /data --entrypoint qlever-index "$IMAGE" \
      -i "$source" -f "$source.nt" -F nt -m 1G -p false > "$dir/index.log" 2>&1 || fail "index of $source, see $dir/index.log"
    echo "$sha" > "$dir/sha256"
    echo "staged $source: $(cat "$dir/triples") triples"
  done < "$DIR/assign.tsv"
}

serve() {
  version_batch "$1" "$2"
  [ -f "$DIR/assign.tsv" ] || fail "nothing staged for $1 batch $2"
  local name
  for name in $(lrb_containers); do docker stop "$name" > /dev/null || fail "stop of $name"; done
  remove_servers
  local source sha port ip
  ip=$(address)
  while IFS=$'\t' read -r source sha port; do
    [ "$(cat "$DIR/$source/sha256" 2>/dev/null)" = "$sha" ] || fail "$source is not staged"
    docker run -d --name "fedshop-$source" --label "$LABEL" --restart no -u "$(id -u):$(id -g)" \
      -v "$DIR/$source:/data" -w /data -p "$port:$port" --entrypoint qlever-server "$IMAGE" \
      -i "$source" -p "$port" "${SERVER_OPTIONS[@]}" > /dev/null || fail "start of $source"
  done < "$DIR/assign.tsv"
  while IFS=$'\t' read -r source sha port; do
    local url=http://127.0.0.1:$port/sparql count
    for _ in $(seq 120); do query "$url" 'ASK { ?s ?p ?o }' > /dev/null && break; sleep 1; done
    count=$(query "$url" 'SELECT (COUNT(*) AS ?n) WHERE { ?s ?p ?o }' |
      python3 -c 'import json,sys; print(json.load(sys.stdin)["results"]["bindings"][0]["n"]["value"])') ||
      fail "$source does not answer, see docker logs fedshop-$source"
    [ "$count" = "$(cat "$DIR/$source/triples")" ] || fail "$source serves $count triples, holds $(cat "$DIR/$source/triples")"
    printf '%s\thttp://%s:%s/sparql\t%s\n' "$source" "$ip" "$port" "$count"
  done < "$DIR/assign.tsv"
}

restart() {
  local ids
  ids=$(docker ps -q --filter "label=$LABEL")
  [ -n "$ids" ] || fail "no FedShop server runs"
  # QLever ignores the stop signal: -t 0 kills it at once instead of after Docker's 10 s.
  docker restart -t 0 $ids > /dev/null || fail "restart"
}

shapes_one() {
  local source=$1 port=$2 out=$3 profile=$4 status verify=()
  rm -rf "${out:?}/$source"
  # The producer sources of publisher are not verified: one target per producer, and the verifier's queries per
  # target ran past QLever's 1800 s on them (batch 0); their shapes are recorded as unverified.
  [[ $source =~ ^producers-g[0-9]$ ]] && verify=(--no-verify)
  # At most 10 GB, so that a generation that explodes fails on its own, not the servers of the node.
  docker run --rm --memory 10g --network host -u "$(id -u):$(id -g)" -v "$out:$out" "$SHAPES_IMAGE" \
    --dataset "$source" --endpoint "http://127.0.0.1:$port/sparql" --config "$out/shapes.json" --out "$out" \
    --families authority "${verify[@]}" > "$out/$source.log" 2>&1
  status=$?
  # The ShExJ of the shapes, next to the ShExC, read by the shape index (local/summaries.sh): the ShExC parser of
  # shex-to-summary does not finish on the 12 MB shapes of the producer sources. rudof (the generator's) reads the
  # ShExC; its ShExJ is written in the form of shex.js, without its @context, its base and "abstract": false.
  if [ "$status" -eq 0 ]; then
    docker run --rm -i --memory 10g -u "$(id -u):$(id -g)" -v "$out:$out" \
      --entrypoint /shape-gen/.venv/bin/python "$SHAPES_IMAGE" - "$out/$source/authority/$profile.shex" \
      "$out/$source/authority/$profile.shexj" >> "$out/$source.log" 2>&1 <<'SHEXJ'
import json, sys
from pyrudof import ReaderMode, Rudof, RudofConfig, ShExFormat
shexc, shexj = sys.argv[1:]
rudof = Rudof(RudofConfig())
rudof.read_shex(open(shexc).read(), format=ShExFormat.ShExC, base='http://example.org/', reader_mode=ReaderMode.Strict)
def plain(value):
    if isinstance(value, dict):
        return {k: plain(v) for k, v in value.items() if not (k == 'abstract' and v is False)}
    return [plain(v) for v in value] if isinstance(value, list) else value
schema = json.loads(rudof.serialize_current_shex(format=ShExFormat.ShExJ))
json.dump({k: plain(v) for k, v in schema.items() if k not in ('@context', 'base')}, open(shexj, 'w'))
SHEXJ
    status=$?
  fi
  python3 - "$out/$source/manifest.json" "$source" "$status" authority "$profile" <<'EOF'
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
    exact = 'unverified' if run['exact'] is None else str(run['exact']).lower()
    print(f"{source}\t{exact}\t{run['targets']}\t{run['generation_seconds']}\t"
          f"{run['verification_seconds']}")
EOF
}

shapes() {
  version_batch "$1" "$2"
  check profile "${3:-}" '^(baseline|iri_regex|or_classes|iri_regex_or_classes)$'
  local out=$DIR/shapes
  rm -rf "$out" && mkdir -p "$out"
  # The generator's own config (built into its image), restricted to the authority family and the profile.
  docker run --rm --entrypoint cat "$SHAPES_IMAGE" shapes.json |
    python3 -c 'import json,sys; c=json.load(sys.stdin); c.update(families=["authority"], profiles=[sys.argv[1]]); print(json.dumps(c, indent=2))' \
      "$3" > "$out/shapes.json" || fail "config of the shapes"
  docker image inspect "$SHAPES_IMAGE" --format '{{.Id}} commit={{index .Config.Labels "commit"}}' > "$out/image"
  export -f shapes_one
  export SHAPES_IMAGE
  # One line per source: source, port, output folder, profile (no word holds a space).
  cut -f1,3 "$DIR/assign.tsv" | sed "s|\$|\t$out\t$3|" |
    xargs -P "$SHAPES_PARALLEL" -L 1 bash -c 'shapes_one "$0" "$1" "$2" "$3"' | sort -V
}

pack() {
  version_batch "$1" "$2"
  tar czf - -C "$DIR" shapes
}

release() {
  remove_servers
  local name
  for name in $(lrb_containers); do docker start "$name" > /dev/null || fail "start of $name"; done
}

case "$command" in
  stage) stage "$@" ;;
  serve) serve "$@" ;;
  restart) restart ;;
  shapes) shapes "$@" ;;
  pack) pack "$@" ;;
  release) release ;;
  *) fail "unknown command: $command" ;;
esac
