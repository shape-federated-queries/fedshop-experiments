#!/usr/bin/env bash
# Restart every FedShop endpoint of the run, then wait until each answers ASK again: the counterpart of
# large_rdf_bench_setup/files/restart_endpoints.sh, with its interface, which run_bench.sh runs before every (engine,
# query) (--before-each). A node serves many sources: it is asked once to restart all of its servers
# (fedshop_node.sh restart, the only command its key runs).
#   restart_endpoints.sh <endpoints.json> <key>
set -uo pipefail
endpoints=$1
key=$2
max_wait=600

mapfile -t urls < <(node -e 'for (const url of require(process.argv[1])) console.log(url)' "$(realpath "$endpoints")")
mapfile -t hosts < <(printf '%s\n' "${urls[@]}" | sed -E 's|^http://([^:/]+).*|\1|' | sort -u)
start=$(date +%s)

# 1. Restart every node's servers at once.
pids=()
for host in "${hosts[@]}"; do
  ssh -i "$key" -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=30 \
    "$host" restart > /dev/null &
  pids+=("$!")
done
failed=0
for pid in "${pids[@]}"; do
  wait "$pid" || failed=$((failed + 1))
done
if [ "$failed" -ne 0 ]; then
  echo "restart_endpoints: $failed of ${#hosts[@]} nodes failed to restart"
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
echo "restart_endpoints: ${#urls[@]} endpoints on ${#hosts[@]} nodes restarted and answering after $(($(date +%s) - start)) s"
