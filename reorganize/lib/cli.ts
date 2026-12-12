#!/usr/bin/env node
import type { Writable } from 'node:stream';
import { parseArgs } from 'node:util';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { publishQuery, specializeQuery, splitWorkload } from './queries.ts';
import { VERSIONS, reorganizeSource } from './reorganize.ts';
import type { Version } from './reorganize.ts';
import { MAPPINGS, readItems, readProducts, writeTriples } from './triples.ts';
import type { Mapping } from './triples.ts';

const USAGE = `Usage:
  fedshop-reorganize source --version specialized|publisher --source <shop>.nq --groups <K> --out <folder>
  fedshop-reorganize triples --mapping none|unshard|publish [--products <products.tsv> ...] <file.nq> ...
  fedshop-reorganize queries --version specialized|publisher --workload <workload.txt> --items <items.tsv> ...
    [--products <products.tsv> ...] --out <folder>`;

/** Runs a command of the CLI, returning its exit code. */
export async function main(argv: string[], out: Writable = process.stdout): Promise<number> {
  const [ command, ...rest ] = argv;
  if (command === 'triples') {
    return triples(rest, out);
  }
  if (command === 'queries') {
    return queries(rest);
  }
  if (command !== 'source') {
    console.error(USAGE);
    return 2;
  }
  const { values } = parseArgs({
    args: rest,
    options: { version: { type: 'string' }, source: { type: 'string' }, groups: { type: 'string' }, out: { type: 'string' }},
  });
  const groups = Number(values.groups);
  if (!VERSIONS.includes(values.version as Version) || !values.source || !values.out ||
    !Number.isInteger(groups) || groups < 1) {
    console.error(USAGE);
    return 2;
  }
  await reorganizeSource({ version: values.version as Version, source: values.source, groups, out: values.out });
  return 0;
}

/** Writes the mapped triples of files, to compare the unions of two versions with sort and cmp. */
async function triples(args: string[], out: Writable): Promise<number> {
  const { values, positionals } = parseArgs({
    args,
    options: { mapping: { type: 'string' }, products: { type: 'string', multiple: true }},
    allowPositionals: true,
  });
  if (!MAPPINGS.includes(values.mapping as Mapping)) {
    console.error(USAGE);
    return 2;
  }
  await writeTriples(positionals, values.mapping as Mapping, readProducts(values.products ?? []), out);
  return 0;
}

/**
 * Writes the workload's queries rewritten for a version, as `<out>/<template>-<instance>.sparql` (`q01-0.sparql`).
 * The groups of the offers and reviews come from the `items.tsv` files, and the producers of the products, for the
 * publisher version, from the `products.tsv` files, of every source of the batch.
 */
function queries(args: string[]): number {
  const { values } = parseArgs({
    args,
    options: {
      version: { type: 'string' }, workload: { type: 'string' }, out: { type: 'string' },
      items: { type: 'string', multiple: true }, products: { type: 'string', multiple: true },
    },
  });
  if (!VERSIONS.includes(values.version as Version) || !values.workload || !values.out || !values.items) {
    console.error(USAGE);
    return 2;
  }
  const items = readItems(values.items);
  const producers = readProducts(values.products ?? []);
  mkdirSync(values.out, { recursive: true });
  // FedShop's workload has Windows line endings.
  for (const instance of splitWorkload(readFileSync(values.workload, 'utf8').replaceAll('\r\n', '\n'))) {
    const text = values.version === 'specialized' ?
      specializeQuery(instance.text, items) :
      publishQuery(instance.text, items, producers);
    writeFileSync(join(values.out, `${instance.name.replace('/instance_', '-')}.sparql`), `${text}\n`);
  }
  return 0;
}

// The entry point, run by the CLI test in a child process.
/* v8 ignore start */
if (import.meta.main) {
  process.exitCode = await main(process.argv.slice(2));
}
/* v8 ignore stop */
