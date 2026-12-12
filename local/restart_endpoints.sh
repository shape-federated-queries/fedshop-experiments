#!/usr/bin/env bash
# Restart every local FedShop endpoint (the QLever containers of local/endpoints.sh), then wait until each answers ASK
# again: the local counterpart of large_rdf_bench_setup/files/restart_endpoints.sh, with its interface, which
# run_bench.sh runs before every (engine, query) (--before-each). The key is the wall's, for SSH; unused here.
#   restart_endpoints.sh <endpoints.json> <key>
set -uo pipefail
endpoints=$1
max_wait=600
LABEL=fedshop-local

mapfile -t urls < <(node -e 'for (const url of require(process.argv[1])) console.log(url)' "$(realpath "$endpoints")")
start=$(date +%s)

# 1. Restart them all. QLever ignores the stop signal: the wall's docker restart kills it after Docker's 10 s timeout,
# on every node at once; here the containers restart one after another, so they are killed at once (-t 0), which
# leaves them in the same state in 5 s instead of 200 s.
mapfile -t containers < <(docker ps -q --filter "label=$LABEL")
if [ "${#containers[@]}" -ne "${#urls[@]}" ]; then
  echo "restart_endpoints: ${#containers[@]} running containers for ${#urls[@]} endpoints"
  exit 1
fi
if ! docker restart -t 0 "${containers[@]}" > /dev/null; then
  echo "restart_endpoints: docker restart failed"
  exit 1
fi

# 2. Wait until each answers.
for url in "${urls[@]}"; do
  until curl -s -m 10 -H 'Accept: application/sparql-results+json' "$url?query=ASK%7B%3Fs%20%3Fp%20%3Fo%7D" |
    grep -q true; do
    if [ $(($(date +%s) - start)) -gt "$max_wait" ]; then
      echo "restart_endpoints: $url does not answer after $max_wait s"
      exit 1
    fi
    sleep 1
  done
done
echo "restart_endpoints: ${#urls[@]} endpoints restarted and answering after $(($(date +%s) - start)) s"
