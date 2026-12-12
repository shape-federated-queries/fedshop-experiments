"""The results of the local FedShop runs, per version, as Markdown tables: one row per query, one column per engine,
each cell the median execution time and HTTP requests of the measured runs, with ✗ for wrong answers and "unsound"
for a source selection missing a relevant source; then, per engine, the queries correct and sound, the total
requests and the geometric mean of the times over the queries every engine answered correctly.
  table.py <version>=<report.json> ...   (the latest run of each version: results/bench/<stamp>/report.json)"""
import json
import math
import sys

ENGINES = ['stock', 'fedup', 'fedup-fedx', 'sass', 'sass-fedx', 'sass-noask', 'sass-s1', 'sass-s12']
NAMES = {'stock': 'stock', 'fedup': 'FedUP', 'fedup-fedx': 'FedUP, FedX plan', 'sass': 'SASS',
         'sass-fedx': 'SASS, FedX plan', 'sass-noask': 'SASS, no ASK reach', 'sass-s1': 'SASS stage 1',
         'sass-s12': 'SASS stages 1–2'}


def table(version: str, path: str) -> list[str]:
    rows = {}
    for experiment in json.load(open(path))['experiments']:
        for query in experiment['queries']:
            if query['status'] != 'not run':
                rows.setdefault(query['query'], {})[experiment['engine']] = query
    queries = sorted(rows, key=lambda name: (int(name[1:3]), int(name.split('-')[1])))
    lines = [f'### {version}', '', '| Query | ' + ' | '.join(NAMES[e] for e in ENGINES) + ' |',
             '|' + '---|' * (len(ENGINES) + 1)]
    for name in queries:
        cells = []
        for engine in ENGINES:
            query = rows[name].get(engine)
            if query is None:
                cells.append('')
            elif query['status'] != 'ok':
                cells.append(query['status'])
            else:
                mark = ('' if query['correct'] else ' ✗') + (' unsound' if query.get('soundSelection') is False else '')
                cells.append(f"{query['executionTime'] / 1000:.2f} s, {query['requests']} req{mark}")
        lines.append(f'| {name} | ' + ' | '.join(cells) + ' |')
    common = [name for name in queries
              if all(rows[name].get(e, {}).get('status') == 'ok' and rows[name][e]['correct'] for e in ENGINES)]
    totals = []
    for engine in ENGINES:
        done = [rows[name][engine] for name in queries if rows[name].get(engine, {}).get('status') == 'ok']
        good = sum(1 for q in done if q['correct'] and q.get('soundSelection') is not False)
        requests = sum(q['requests'] for q in done)
        times = [rows[name][engine]['executionTime'] / 1000 for name in common]
        mean = math.exp(sum(math.log(t) for t in times) / len(times)) if times else float('nan')
        totals.append(f'{good}/{len(queries)} ok, {requests} req, {mean:.2f} s')
    lines += [f'| **all** | ' + ' | '.join(totals) + ' |', '',
              f'Median of the measured runs: time, HTTP requests. ✗ wrong answers; unsound: a relevant source not '
              f'selected. **all**: the queries correct and sound, the total requests, and the geometric mean of the '
              f'times over the {len(common)} queries every engine answered correctly.', '']
    return lines


if __name__ == '__main__':
    for argument in sys.argv[1:]:
        version, path = argument.split('=', 1)
        print('\n'.join(table(version, path)))
