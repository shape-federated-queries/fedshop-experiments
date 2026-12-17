"""Writes the path targets of every source of a local FedShop batch: one target per prefix of the IRI subjects made
of their authority and their first path segment, when a second one follows, so that the IRIs of a specialized
shop under g<g>/ and the description of the shop, which has no such segment, get distinct targets and stems.
The selectors are exact and disjoint: a subject belongs to the target of REPLACE(STR(?s), PREFIX, "$1").
    python3 local/path_targets.py <endpoints.tsv> <out folder>
Writes <out folder>/<source>.json in the format of the generator's targets.json, for local/shapes.sh (TARGETS_DIR).
"""

import json
import sys
import urllib.parse
import urllib.request
from pathlib import Path

# The scheme and authority, then the first path segment with its slash when another slash follows it.
PREFIX = r"^([^:/?#]+://[^/?#]*/(?:[^/?#]*/)?).*$"
LABEL = "http://example.org/shapes/{source}/Path_{index}"


def sparql_literal(value: str) -> str:
    return json.dumps(value)


def select(endpoint: str, query: str) -> list[dict[str, dict[str, str]]]:
    request = urllib.request.Request(
        endpoint,
        data=urllib.parse.urlencode({"query": query}).encode(),
        headers={"Accept": "application/sparql-results+json"},
    )
    with urllib.request.urlopen(request, timeout=600) as response:
        return json.load(response)["results"]["bindings"]


def selector(prefix: str) -> str:
    # The prefix is bound to a variable first: shex-to-summary reads a selector `REPLACE(...) = "<value>"` as an
    # authority target, whose entities would then be the IRIs under "<value>/", missing those of the path. Unread,
    # the target is unknown, and the stem of the shape gives its entities.
    return (
        "SELECT ?s WHERE { { SELECT DISTINCT ?s WHERE { ?s ?p ?o FILTER(isIRI(?s)) } } "
        f"BIND(REPLACE(STR(?s), {sparql_literal(PREFIX)}, \"$1\") AS ?prefix) FILTER(?prefix = {sparql_literal(prefix)}) }}"
    )


def targets(source: str, endpoint: str) -> dict[str, object]:
    rows = select(
        endpoint,
        "SELECT DISTINCT ?prefix WHERE { { SELECT DISTINCT ?s WHERE { ?s ?p ?o FILTER(isIRI(?s)) } } "
        f"BIND(REPLACE(STR(?s), {sparql_literal(PREFIX)}, \"$1\") AS ?prefix) }}",
    )
    prefixes = sorted(row["prefix"]["value"] for row in rows)
    return {
        "family": "authority",
        "targets": [
            {"label": LABEL.format(source=source, index=index), "selector": selector(prefix)}
            for index, prefix in enumerate(prefixes)
        ],
    }


def main(endpoints: Path, out: Path) -> None:
    out.mkdir(parents=True, exist_ok=True)
    for line in endpoints.read_text().splitlines():
        source, endpoint = line.split("\t")[:2]
        document = targets(source, endpoint)
        (out / f"{source}.json").write_text(json.dumps(document, indent=2) + "\n")
        print(f"{source}\t{len(document['targets'])}")


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2]))
