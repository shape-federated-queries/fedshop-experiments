"""Checks MODEL.md's invariant on the answers: every query of a derived version (specialized, publisher) has the
original answers under the mapping of the IRIs, as sets. With the standard library only, independently of the
reorganizer, from the IRI patterns of MODEL.md and the maps that the reorganizer writes per source (items.tsv: the
group of every offer and review; products.tsv: the producer of every product):
- specialized: removing the segment g<g>/ after the authority from the answers gives the original answers;
- publisher: in the original answers, every copy (http://www.<shop>.fr/<Kind><n>) and catalogue IRI of a product,
  producer, type or feature becomes its canonical IRI, and every offer and review gets the segment of its group;
  this gives the publisher answers.
Exits 1 if a query has other answers.
  compare_versions.py --version specialized|publisher --original <ground-truth folder> --derived <ground-truth folder>
    --maps <reorganized folder of the version> --out <file>"""
import argparse
import json
import re
import sys
from pathlib import Path

BSBM = 'http://www4.wiwiss.fu-berlin.de/bizer/bsbm/v01/vocabulary/'
KINDS = '(ProductType|ProductFeature|Producer|Product)'
COPY = re.compile(rf'^<http://www\.(?:vendor|ratingsite)\d+\.fr/{KINDS}(\d+)>$')
CATALOGUE = re.compile(rf'^<{re.escape(BSBM)}{KINDS}(\d+)>$')
ITEM = re.compile(r'^<(http://www\.(?:vendor|ratingsite)\d+\.fr/)((?:Offer|Review)\d+)>$')
SEGMENT = re.compile(r'^<(http://www\.(?:vendor|ratingsite)\d+\.fr/)g\d+/')


def unshard(term: str) -> str:
    return SEGMENT.sub(r'<\1', term)


def publish(term: str, items: dict[str, int], producers: dict[int, int]) -> str:
    entity = COPY.match(term) or CATALOGUE.match(term)
    if entity:
        kind, number = entity.group(1), int(entity.group(2))
        if kind == 'Product':
            return f'<http://www.producer{producers[number]}.fr/Product{number}>'
        if kind == 'Producer':
            return f'<http://www.producer{number}.fr/Producer{number}>'
        return f'<http://www.catalog.fr/{kind}{number}>'
    item = ITEM.match(term)
    if item:
        return f'<{item.group(1)}g{items[item.group(1) + item.group(2)]}/{item.group(2)}>'
    return term


def answers(path: Path, mapping) -> set[tuple[tuple[str, str], ...]]:
    return {tuple(sorted((variable, mapping(term)) for variable, term in answer.items()))
            for answer in json.loads(path.read_text())['answers']}


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--version', choices=['specialized', 'publisher'], required=True)
    parser.add_argument('--original', type=Path, required=True)
    parser.add_argument('--derived', type=Path, required=True)
    parser.add_argument('--maps', type=Path, required=True)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args(argv)

    items: dict[str, int] = {}
    producers: dict[int, int] = {}
    for path in args.maps.glob('*/items.tsv'):
        for line in path.read_text().splitlines():
            item, group = line.split('\t')
            items[item] = int(group)
    for path in args.maps.glob('*/products.tsv'):
        for line in path.read_text().splitlines():
            product, producer = line.split('\t')
            producers[int(product)] = int(producer)

    same, different = [], []
    for derived in sorted(args.derived.glob('q*-*.json')):
        original = args.original / derived.name
        if args.version == 'specialized':
            left, right = answers(original, lambda term: term), answers(derived, unshard)
        else:
            left = answers(original, lambda term: publish(term, items, producers))
            right = answers(derived, lambda term: term)
        if left == right:
            same.append(derived.stem)
        else:
            different.append(f'{derived.stem} (original {len(left)} mapped answers, {args.version} {len(right)}; '
                             f'{len(left - right)} only in the original, {len(right - left)} only in {args.version})')
    lines = [f'{args.version}: same answers as the original under the mapping: {len(same)}',
             f'different: {len(different)}', *(f'  {line}' for line in different)]
    args.out.write_text('\n'.join(lines) + '\n')
    print('\n'.join(lines))
    return 1 if different else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
