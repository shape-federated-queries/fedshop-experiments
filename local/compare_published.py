"""Compares the ground truth of the original queries with FedShop's published results (gen-model.zip of the Zenodo
record, benchmark/generation/<template>/instance_<i>/batch_<k>/results.csv, computed by FedShop with Virtuoso), as
sets of rows: the published CSV loses the kind of every term (IRI or literal, language, datatype) and lists some rows
twice, so the terms are compared by their value, numbers as numbers. Exits 1 if a query has other answers.
  compare_published.py --published <generation folder> --batch <k> --truth <ground-truth folder> --out <file>"""
import argparse
import csv
import json
import re
import sys
from pathlib import Path

LITERAL = re.compile(r'^"(.*)"(?:@[\w-]+|\^\^<([^>]+)>)?$', re.S)


def number_or_text(text: str) -> str:
    try:
        return repr(float(text))
    except ValueError:
        return text


def value(term: str) -> str:
    """The value of an N-Triples term, as the published CSV writes it."""
    if term.startswith('<'):
        return term[1:-1]
    match = LITERAL.match(term)
    return number_or_text(match.group(1) if match else term)


def published_rows(path: Path) -> tuple[int, set[tuple[tuple[str, str], ...]]]:
    with path.open(newline='', encoding='utf-8') as file:
        rows = list(csv.DictReader(file))
    return len(rows), {tuple(sorted((k, number_or_text(v)) for k, v in row.items() if v != '')) for row in rows}


def our_rows(path: Path) -> set[tuple[tuple[str, str], ...]]:
    answers = json.loads(path.read_text())['answers']
    return {tuple(sorted((k, value(v)) for k, v in answer.items())) for answer in answers}


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--published', type=Path, required=True)
    parser.add_argument('--batch', type=int, required=True)
    parser.add_argument('--truth', type=Path, required=True)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args(argv)

    same, duplicated, different = [], [], []
    for truth in sorted(args.truth.glob('q*-*.json')):
        template, instance = truth.stem.split('-')
        count, published = published_rows(
            args.published / template / f'instance_{instance}' / f'batch_{args.batch}' / 'results.csv')
        ours = our_rows(truth)
        if published != ours:
            different.append(f'{truth.stem} (published {len(published)} distinct answers, ours {len(ours)})')
        elif count > len(published):
            duplicated.append(truth.stem)
        else:
            same.append(truth.stem)
    lines = [f'same answers: {len(same)}',
             f'same answers, with rows listed twice in the published result: {len(duplicated)} {" ".join(duplicated)}',
             f'different: {len(different)}', *(f'  {line}' for line in different)]
    args.out.write_text('\n'.join(lines) + '\n')
    print('\n'.join(lines))
    return 1 if different else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
