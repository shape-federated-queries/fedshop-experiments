"""The ground truth of every query over the sources of one version of a FedShop batch, with the code of the mini
benchmark (minibench.queries: union_store and ground_truth, over Oxigraph), so that fedbench checks it as the mini
benchmark's: the answers, and the relevant sources of every triple pattern. Run by local/queries.sh, with
uv run --project <mini benchmark>.

Every source is the graph of its placeholder (urn:dataset:<source>), as in the summaries; local/queries.sh binds
them to the endpoints. Writes <out>/<query>.json and <out>/ground-truth.tsv (per query: answers, answers without
the LIMIT, solutions, patterns, relevant sources per pattern)."""
import argparse
import json
import sys
import time
from dataclasses import asdict
from pathlib import Path

import pyoxigraph as ox
from minibench.queries import ground_truth, union_store


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--endpoints', type=Path, required=True, help='endpoints.tsv: source, URL, triples')
    parser.add_argument('--data', type=Path, required=True, help='folder of <source>/<source>.nt')
    parser.add_argument('--queries', type=Path, required=True, help='folder of <query>.sparql')
    parser.add_argument('--placeholder', default='urn:dataset:')
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--store', type=Path,
                        help='an empty folder: build the store on disk there, for batches that do not fit in memory')
    args = parser.parse_args(argv)

    sources = [line.split('\t')[0] for line in args.endpoints.read_text().splitlines() if line.strip()]
    graphs = {source: args.placeholder + source for source in sources}
    began = time.monotonic()
    if args.store is None:
        store = union_store({source: (args.data / source / f'{source}.nt').read_text() for source in sources}, graphs)
    else:
        store = disk_union_store(args.store, {source: args.data / source / f'{source}.nt' for source in sources},
                                 graphs)
    print(f'{len(sources)} sources loaded in {time.monotonic() - began:.0f} s', file=sys.stderr)

    args.out.mkdir(parents=True, exist_ok=True)
    rows = ['query\tanswers\tanswers_without_limit\tsolutions\tpatterns\trelevant_sources']
    for path in sorted(args.queries.glob('*.sparql')):
        began = time.monotonic()
        truth = ground_truth(path.read_text(), store)
        record = {'query': path.stem, 'source': f'queries/{path.name}', 'constants': {}, 'endpoints': graphs}
        (args.out / f'{path.stem}.json').write_text(json.dumps(record | asdict(truth), indent=2) + '\n')
        relevant = ','.join(str(len(found)) for found in truth.relevant_sources.values())
        rows.append(f'{path.stem}\t{len(truth.answers)}\t{len(truth.answers_without_limit)}\t{truth.solutions}\t'
                    f'{len(truth.relevant_sources)}\t{relevant}')
        print(f'{path.stem}: {len(truth.answers)} answers, {truth.solutions} solutions, relevant {relevant}, '
              f'{time.monotonic() - began:.1f} s', file=sys.stderr)
    (args.out / 'ground-truth.tsv').write_text('\n'.join(rows) + '\n')
    return 0


def disk_union_store(path: Path, files: dict[str, Path], graphs: dict[str, str]) -> ox.Store:
    """union_store of the mini benchmark, on disk: every source in the named graph of its placeholder, and their
    union, a set of triples, in the default graph. Loaded with bulk_load, which reads the files without holding them
    in memory."""
    if path.exists() and any(path.iterdir()):
        raise SystemExit(f'{path} is not empty')
    store = ox.Store(str(path))
    for source in sorted(files):
        store.bulk_load(path=str(files[source]), format=ox.RdfFormat.N_TRIPLES, to_graph=ox.NamedNode(graphs[source]))
        store.bulk_load(path=str(files[source]), format=ox.RdfFormat.N_TRIPLES, to_graph=ox.DefaultGraph())
    store.optimize()
    return store


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
