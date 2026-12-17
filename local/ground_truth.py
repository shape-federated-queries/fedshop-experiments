# /// script
# requires-python = "==3.11.*"
# dependencies = ["pyoxigraph==0.4.11", "rdflib==7.1.4", "pyparsing==3.3.3"]
# ///
"""The ground truth of every query over the sources of one version of a FedShop batch: its answers over the union of
the sources, and, for every triple pattern, the sources storing one of its instances in a solution of the graph
pattern (its relevant sources), against which fedbench checks the answers and the source selection of every engine.
Run by local/queries.sh, with uv run --script, in the environment locked in local/ground_truth.py.lock.

Every source is the graph of its placeholder (urn:dataset:<source>), as in the summaries; local/queries.sh binds
them to the endpoints. Writes <out>/<query>.json and <out>/ground-truth.tsv (per query: answers, answers without
the LIMIT, solutions, patterns, relevant sources per pattern)."""
import argparse
import json
import re
import sys
import time
from collections.abc import Iterator, Mapping
from dataclasses import asdict, dataclass
from pathlib import Path

import pyoxigraph as ox
from rdflib.plugins.sparql import prepareQuery
from rdflib.term import BNode, Literal, URIRef, Variable

PREFIX = re.compile(r'PREFIX\s+([A-Za-z0-9_.-]*):\s*<([^>]*)>', re.IGNORECASE)
LIMIT = re.compile(r'\b(LIMIT|OFFSET)\s+\d+', re.IGNORECASE)
ORDER = re.compile(r'\bORDER\s+BY\b[^{}]*$', re.IGNORECASE)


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


def union_store(sources: Mapping[str, str], graphs: Mapping[str, str]) -> ox.Store:
    """The sources (name -> N-Triples), each in its named graph, and their union, a set of triples, in the default
    graph. Queries are evaluated over the default graph: the store's union-of-graphs mode would count a triple stored
    by two sources twice, whereas a federation is queried as the union of its graphs (an RDF graph, so a set)."""
    store = ox.Store()
    for name, ntriples in sorted(sources.items()):
        store.load(ntriples.encode(), ox.RdfFormat.N_TRIPLES, to_graph=ox.NamedNode(graphs[name]))
        store.load(ntriples.encode(), ox.RdfFormat.N_TRIPLES, to_graph=ox.DefaultGraph())
    return store


def disk_union_store(path: Path, files: dict[str, Path], graphs: dict[str, str]) -> ox.Store:
    """union_store on disk, for the batches that do not fit in memory. Loaded with bulk_load, which reads the files
    without holding them in memory."""
    if path.exists() and any(path.iterdir()):
        raise SystemExit(f'{path} is not empty')
    store = ox.Store(str(path))
    for source in sorted(files):
        store.bulk_load(path=str(files[source]), format=ox.RdfFormat.N_TRIPLES, to_graph=ox.NamedNode(graphs[source]))
        store.bulk_load(path=str(files[source]), format=ox.RdfFormat.N_TRIPLES, to_graph=ox.DefaultGraph())
    store.optimize()
    return store


@dataclass(frozen=True)
class TriplePattern:
    subject: str
    predicate: str
    object: str

    def __str__(self) -> str:
        return f'{self.subject} {self.predicate} {self.object}'


@dataclass(frozen=True)
class GroundTruth:
    answers: list[dict[str, str]]
    has_limit: bool
    answers_without_limit: list[dict[str, str]]
    solutions: int
    relevant_sources: dict[str, list[str]]


def ground_truth(query: str, store: ox.Store) -> GroundTruth:
    """The answers of the query over the union, and the relevant sources of each triple pattern."""
    answers = _answers(query, store)
    has_limit = LIMIT.search(query) is not None
    full = _answers(LIMIT.sub('', query), store) if has_limit else answers
    patterns = triple_patterns(query)
    relevant: dict[str, set[str]] = {str(tp): set() for tp in patterns}
    solutions = 0
    for solution in _select(store, f'{_header(query)}\nSELECT * WHERE {graph_pattern(query)}'):
        solutions += 1
        for tp in patterns:
            for graph in _graphs(store, tp, solution):
                relevant[str(tp)].add(graph)
    return GroundTruth(
        answers=answers,
        has_limit=has_limit,
        answers_without_limit=full,
        solutions=solutions,
        relevant_sources={key: sorted(value) for key, value in relevant.items()},
    )


def triple_patterns(query: str) -> list[TriplePattern]:
    """The triple patterns of a query, in the order of its algebra, without duplicates."""
    found: list[TriplePattern] = []
    _collect(prepareQuery(query).algebra, found)
    return list(dict.fromkeys(found))


def _collect(node: object, found: list[TriplePattern]) -> None:
    if isinstance(node, Mapping):
        if getattr(node, 'name', None) == 'BGP':
            found.extend(TriplePattern(*(_n3(term) for term in triple)) for triple in node['triples'])
        for value in node.values():
            _collect(value, found)
    elif isinstance(node, (list, tuple)):
        for value in node:
            _collect(value, found)


def _n3(term: object) -> str:
    if isinstance(term, Variable):
        return f'?{term}'
    if isinstance(term, (URIRef, Literal, BNode)):
        return str(term.n3())
    raise ValueError(f'unexpected term {term!r}')


def graph_pattern(query: str) -> str:
    """The text of the outermost group graph pattern of a SELECT query."""
    start = query.index('{', re.search(r'\bSELECT\b', query, re.IGNORECASE).end())  # type: ignore[union-attr]
    depth = 0
    in_string: str | None = None
    for index in range(start, len(query)):
        char = query[index]
        if in_string:
            if char == in_string and query[index - 1] != '\\':
                in_string = None
        elif char in '"\'':
            in_string = char
        elif char == '{':
            depth += 1
        elif char == '}':
            depth -= 1
            if depth == 0:
                return query[start : index + 1]
    raise ValueError('unbalanced braces')


def _header(query: str) -> str:
    return '\n'.join(match.group(0) for match in PREFIX.finditer(query))


def _select(store: ox.Store, query: str) -> ox.QuerySolutions:
    results = store.query(query)
    if not isinstance(results, ox.QuerySolutions):
        raise ValueError('not a SELECT query')
    return results


def _answers(query: str, store: ox.Store) -> list[dict[str, str]]:
    results = _select(store, query)
    variables = [variable.value for variable in results.variables]
    rows = [
        {variable: _term_n3(solution[variable]) for variable in variables if solution[variable] is not None}
        for solution in results
    ]
    if ORDER.search(query) is None:
        rows.sort(key=lambda row: sorted(row.items()))
    return rows


def _term_n3(term: object) -> str:
    if isinstance(term, ox.BlankNode):
        return '_:b'
    if isinstance(term, ox.NamedNode):
        return f'<{term.value}>'
    if isinstance(term, ox.Literal):
        return str(term)
    raise ValueError(f'unexpected answer {term!r}')


def _graphs(store: ox.Store, tp: TriplePattern, solution: ox.QuerySolution) -> Iterator[str]:
    """The graphs storing the instance of the triple pattern in the solution, if all its variables are bound."""
    terms = []
    for text in (tp.subject, tp.predicate, tp.object):
        if text.startswith('?'):
            value = solution[text[1:]]
            if value is None:
                return
            terms.append(value)
        else:
            terms.append(_parse_term(text))
    for quad in store.quads_for_pattern(terms[0], terms[1], terms[2], None):
        if isinstance(quad.graph_name, ox.NamedNode):
            yield quad.graph_name.value


def _parse_term(n3: str) -> object:
    parsed = list(ox.parse(f'<urn:s> <urn:p> {n3} .'.encode(), ox.RdfFormat.N_TRIPLES))
    return parsed[0].object


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
