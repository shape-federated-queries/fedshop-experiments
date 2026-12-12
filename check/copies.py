#!/usr/bin/env python3
"""Checks the copies of the catalogue entities in original FedShop sources, independently of reorganize/.

The publisher version (MODEL.md) maps every copy of a catalogue entity, such as <http://www.vendor0.fr/Product5>, to
one IRI chosen by the kind and number of the copy, and merges the descriptions of the copies. This is sound only if:
  1. naming: a copy that links to a catalogue entity (owl:sameAs) links to the one of the same kind and number;
  2. consistency: the copies of an entity have the same description in every source, once the IRIs they mention are
     read as catalogue entities and owl:sameAs is left out. Two descriptions that differ are a conflict when some
     predicate has different values in them, and partial when one is contained in the other;
  3. producers: the producer of every copy of a product is the producer of the product in the catalogue.

    copies.py --catalogue <catalogue-products.tsv> --out <report.json> [--examples 10] <source.nq> ...

Writes the counts and up to --examples examples of every violation, and exits 1 when there is any violation.
"""
import argparse
import hashlib
import json
import re
import sys
from collections import defaultdict

KINDS = '(ProductType|ProductFeature|Producer|Product)'
COPY = re.compile(rf'^http://www\.(?:vendor|ratingsite)\d+\.fr/{KINDS}(\d+)$')
CATALOGUE = re.compile(rf'^http://www4\.wiwiss\.fu-berlin\.de/bizer/bsbm/v01/vocabulary/{KINDS}(\d+)$')
SAME_AS = 'http://www.w3.org/2002/07/owl#sameAs'
PRODUCER = 'http://www4.wiwiss.fu-berlin.de/bizer/bsbm/v01/vocabulary/producer'
# An N-Quads line: subject, predicate, object, optional graph. A literal may hold any character but an unescaped quote.
TERM = r'<[^>]*>|_:\S+|"(?:[^"\\]|\\.)*"(?:@[A-Za-z0-9-]+|\^\^<[^>]*>)?'
QUAD = re.compile(rf'^\s*({TERM})\s+(<[^>]*>)\s+({TERM})(?:\s+({TERM}))?\s*\.\s*$')


def parse(line):
    """The subject, predicate and object of an N-Quads line, as written, or None for a blank or comment line."""
    if not line.strip() or line.lstrip().startswith('#'):
        return None
    match = QUAD.match(line)
    if match is None:
        raise ValueError(f'not an N-Quads line: {line[:200]}')
    return match.group(1), match.group(2), match.group(3)


def entity(term, pattern):
    """The catalogue entity, (kind, number), named by an IRI term written <...> if it matches pattern, else None."""
    if not term.startswith('<'):
        return None
    match = pattern.match(term[1:-1])
    return None if match is None else (match.group(1), int(match.group(2)))


def key(term):
    """A term with every copy and catalogue IRI replaced by the name of its catalogue entity."""
    found = entity(term, COPY) or entity(term, CATALOGUE)
    return term if found is None else f'catalogue:{found[0]}{found[1]}'


def read_source(path):
    """The descriptions of the copies of one source, {entity: {(predicate, object key)}}, and its owl:sameAs links,
    [(copy entity, target term)]."""
    descriptions = defaultdict(set)
    links = []
    with open(path, encoding='utf-8') as lines:
        for line in lines:
            triple = parse(line)
            if triple is None:
                continue
            subject, predicate, obj = triple
            copy = entity(subject, COPY)
            if copy is None:
                continue
            if predicate[1:-1] == SAME_AS:
                links.append((copy, obj))
            else:
                descriptions[copy].add((predicate, key(obj)))
    return descriptions, links


def compare(first, second):
    """`conflict` if a predicate has different values in two descriptions, `partial` if one contains the other, and
    None if they are equal."""
    if first == second:
        return None
    if first <= second or second <= first:
        return 'partial'
    values = lambda description: {p: {o for q, o in description if q == p} for p, _ in description}
    one, two = values(first), values(second)
    return 'conflict' if any(one[p] != two[p] for p in one.keys() & two.keys()) else 'partial'


def check(paths, catalogue_products, examples):
    """The report of the three checks over the sources at paths."""
    report = {'sources': len(paths), 'entities': 0, 'copies': 0, 'copies_without_link': 0,
              'naming_violations': 0, 'partial_entities': 0, 'conflicting_entities': 0, 'producer_mismatches': 0}
    found = defaultdict(list)
    # Per entity, the distinct descriptions seen: digest -> (description, first source).
    seen = defaultdict(dict)
    linked = set()
    for path in paths:
        descriptions, links = read_source(path)
        for copy, target in links:
            linked.add((path, copy))
            if entity(target, CATALOGUE) != copy:
                report['naming_violations'] += 1
                found['naming_violations'].append({'source': path, 'copy': f'{copy[0]}{copy[1]}', 'target': target})
        for copy, description in descriptions.items():
            report['copies'] += 1
            report['copies_without_link'] += (path, copy) not in linked
            digest = hashlib.sha256('\n'.join(sorted(map('\t'.join, description))).encode()).hexdigest()
            seen[copy].setdefault(digest, (frozenset(description), path))
            if copy[0] == 'Product':
                producers = {o for p, o in description if p[1:-1] == PRODUCER}
                expected = {f'catalogue:Producer{catalogue_products[copy[1]]}'} if copy[1] in catalogue_products else set()
                if producers != expected:
                    report['producer_mismatches'] += 1
                    found['producer_mismatches'].append({'source': path, 'product': copy[1],
                                                         'producers': sorted(producers), 'catalogue': sorted(expected)})
    report['entities'] = len(seen)
    for copy, variants in sorted(seen.items()):
        descriptions = list(variants.values())
        kinds = {compare(descriptions[0][0], other[0]) for other in descriptions[1:]} - {None}
        if not kinds:
            continue
        kind = 'conflicting_entities' if 'conflict' in kinds else 'partial_entities'
        report[kind] += 1
        first, other = descriptions[0], descriptions[1]
        found[kind].append({'entity': f'{copy[0]}{copy[1]}', 'variants': len(descriptions),
                            'only_in': {first[1]: sorted(map(list, first[0] - other[0])),
                                        other[1]: sorted(map(list, other[0] - first[0]))}})
    report['examples'] = {name: items[:examples] for name, items in sorted(found.items())}
    return report


def read_catalogue(path):
    """The producer of every product of the catalogue, from catalogue-products.tsv (product, producer per line)."""
    with open(path, encoding='utf-8') as lines:
        return {int(product): int(producer) for product, producer in (line.split('\t') for line in lines if line.strip())}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--catalogue', required=True)
    parser.add_argument('--out', required=True)
    parser.add_argument('--examples', type=int, default=10)
    parser.add_argument('sources', nargs='+')
    args = parser.parse_args(argv)
    report = check(args.sources, read_catalogue(args.catalogue), args.examples)
    with open(args.out, 'w', encoding='utf-8') as out:
        json.dump(report, out, indent=2)
        out.write('\n')
    violations = sum(report[name] for name in
                     ('naming_violations', 'partial_entities', 'conflicting_entities', 'producer_mismatches'))
    print(json.dumps({name: value for name, value in report.items() if name != 'examples'}))
    return 1 if violations else 0


if __name__ == '__main__':
    sys.exit(main())
