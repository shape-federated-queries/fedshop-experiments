import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Writable } from 'node:stream';
import { DataFactory } from 'rdf-data-factory';
import { describe, expect, it, vi } from 'vitest';
import { main } from '../lib/cli.ts';
import { BSBM, canonicalIri, parseCatalogue, parseLocal, producersGraph, unshard } from '../lib/iri.ts';
import { SourceIndex } from '../lib/source-index.ts';
import { mapTriple, ntriples, readItems, readProducts } from '../lib/triples.ts';

const DF = new DataFactory();
const V = 'http://www.vendor0.fr/';
const FIXTURES = join(import.meta.dirname, 'fixtures');
const CLI = join(import.meta.dirname, '..', 'lib', 'cli.ts');

function quad(subject: string, predicate: string, object: string): ReturnType<typeof DF.quad> {
  return DF.quad(DF.namedNode(subject), DF.namedNode(predicate), DF.namedNode(object), DF.namedNode(V));
}

/** A writable stream collecting what is written to it, with a write buffer of one byte to exercise draining. */
function collect(): { stream: Writable; text: () => string } {
  const chunks: string[] = [];
  const stream = new Writable({
    highWaterMark: 1,
    write(chunk: Buffer, _encoding, done): void {
      chunks.push(chunk.toString());
      setImmediate(done);
    },
  });
  return { stream, text: () => chunks.join('') };
}

describe('IRIs', () => {
  it('parses the entities of a source and of the catalogue, and nothing else', () => {
    expect(parseLocal(`${V}Offer12`)).toEqual({ shop: 'vendor0', kind: 'Offer', number: 12 });
    expect(parseLocal('http://www.ratingsite3.fr/Person4')).toEqual({ shop: 'ratingsite3', kind: 'Person', number: 4 });
    expect(parseLocal(`${V}g1/Offer12`)).toBeUndefined();
    expect(parseLocal('http://www.producer2.fr/Product5')).toBeUndefined();
    expect(() => parseLocal(`${V}Basket3`)).toThrow(`unknown kind of entity ${V}Basket3`);
    expect(parseCatalogue(`${BSBM}ProductFeature8`)).toEqual({ kind: 'ProductFeature', number: 8 });
    expect(parseCatalogue(`${BSBM}Product`)).toBeUndefined();
  });

  it('names the canonical entities, and removes the group segment', () => {
    const producerOf = (product: number): number => product * 10;
    expect(producersGraph(3)).toBe('http://www.producers.fr/g3/');
    expect([ 'Product', 'Producer', 'ProductType', 'ProductFeature' ].map(kind =>
      canonicalIri(kind as 'Product', 3, producerOf))).toEqual([
      'http://www.producer30.fr/Product3', 'http://www.producer3.fr/Producer3',
      'http://www.catalog.fr/ProductType3', 'http://www.catalog.fr/ProductFeature3',
    ]);
    expect(unshard(`${V}g12/Offer1`)).toBe(`${V}Offer1`);
    expect(unshard('http://www.producer2.fr/g1/Product5')).toBe('http://www.producer2.fr/g1/Product5');
  });
});

describe('the index of a source', () => {
  it('rejects data outside the model', () => {
    const index = new SourceIndex('vendor0', 2);
    expect(() => index.add(quad(`${V}Product5`, 'http://www.w3.org/2002/07/owl#sameAs', `${BSBM}Product6`)))
      .toThrow(`${V}Product5 owl:sameAs ${BSBM}Product6: not its catalogue entity`);
    expect(() => index.add(quad(`${V}Product5`, 'http://www.w3.org/2002/07/owl#sameAs', 'http://other.org/x')))
      .toThrow('not its catalogue entity');
    expect(() => index.add(quad(`${V}Offer1`, `${BSBM}product`, 'http://www.vendor1.fr/Product5')))
      .toThrow('http://www.vendor1.fr/Product5 is not in the authority of vendor0');
    expect(() => index.local(DF.blankNode('b1'))).toThrow('b1 is not an entity of vendor0');
    expect(() => index.producerOf(5)).toThrow('vendor0 has no producer for Product5');
    expect(() => index.productOf(`${V}Offer1`)).toThrow(`${V}Offer1 has no product`);
    expect(() => index.groupsOf(`${V}ProductType7`, { shop: 'vendor0', kind: 'ProductType', number: 7 }))
      .toThrow(`${V}ProductType7 is used by no product or review of its source`);
    expect(() => index.groupsOf(`${V}Person4`, { shop: 'vendor0', kind: 'Person', number: 4 }))
      .toThrow(`${V}Person4 is used by no product or review of its source`);
    // A shop without offers or reviews still has a source, the one of group 0.
    expect(index.groupsOf(`${V}Vendor0`, { shop: 'vendor0', kind: 'Vendor', number: 0 })).toEqual([ 0 ]);
  });

  it('ignores literal objects and the predicates it does not index', () => {
    const index = new SourceIndex('vendor0', 2);
    index.add(DF.quad(DF.namedNode(`${V}Product5`), DF.namedNode(`${BSBM}producer`), DF.literal('2')));
    index.add(quad(`${V}Offer1`, `${BSBM}vendor`, `${V}Vendor0`));
    expect(index.products()).toEqual([]);
  });
});

describe('triples', () => {
  it('writes terms in N-Triples', () => {
    expect(ntriples(DF.blankNode('b1'))).toBe('_:b1');
    expect(ntriples(DF.literal('a "b"\\\n\r'))).toBe('"a \\"b\\"\\\\\\n\\r"');
    expect(ntriples(DF.literal('x', 'en'))).toBe('"x"@en');
    expect(ntriples(DF.literal('1', DF.namedNode('http://www.w3.org/2001/XMLSchema#integer'))))
      .toBe('"1"^^<http://www.w3.org/2001/XMLSchema#integer>');
    expect(() => ntriples(DF.variable('x'))).toThrow('unexpected Variable in a triple');
  });

  it('maps the triples of a version onto another', () => {
    const producers = new Map([ [ 5, 2 ] ]);
    const offer = quad(`${V}g0/Offer1`, `${BSBM}product`, `${V}g0/Product5`);
    expect(mapTriple(offer, 'none', producers))
      .toBe(`<${V}g0/Offer1> <${BSBM}product> <${V}g0/Product5>`);
    expect(mapTriple(offer, 'unshard', producers)).toBe(`<${V}Offer1> <${BSBM}product> <${V}Product5>`);
    expect(mapTriple(offer, 'publish', producers))
      .toBe(`<${V}g0/Offer1> <${BSBM}product> <http://www.producer2.fr/Product5>`);
    expect(mapTriple(quad(`${V}g0/Product5`, 'http://www.w3.org/2002/07/owl#sameAs', `${BSBM}Product5`),
      'publish', producers)).toBeUndefined();
    expect(() => mapTriple(quad(`${V}g0/Offer1`, `${BSBM}product`, `${V}g0/Product6`), 'publish', producers))
      .toThrow('no producer for Product6');
  });

  it('reads the producers of the products, and rejects a product with two', () => {
    const folder = mkdtempSync(join(tmpdir(), 'products-'));
    writeFileSync(join(folder, 'a.tsv'), '5\t2\n6\t3\n');
    writeFileSync(join(folder, 'b.tsv'), '5\t2\n');
    writeFileSync(join(folder, 'c.tsv'), '6\t4\n');
    expect([ ...readProducts([ join(folder, 'a.tsv'), join(folder, 'b.tsv') ]) ]).toEqual([ [ 5, 2 ], [ 6, 3 ] ]);
    expect(() => readProducts([ join(folder, 'a.tsv'), join(folder, 'c.tsv') ]))
      .toThrow('Product6 has the producers 3 and 4');
  });
});

describe('the CLI', () => {
  it('rejects bad commands and options', async() => {
    const error = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    expect(await main([])).toBe(2);
    expect(await main([ 'source', '--version', 'other', '--source', 'a.nq', '--groups', '2', '--out', 'o' ])).toBe(2);
    expect(await main([ 'source', '--version', 'publisher', '--source', 'a.nq', '--groups', '0', '--out', 'o' ])).toBe(2);
    expect(await main([ 'source', '--version', 'publisher', '--groups', '2', '--out', 'o' ])).toBe(2);
    expect(await main([ 'source', '--version', 'publisher', '--source', 'a.nq', '--groups', '2' ])).toBe(2);
    expect(await main([ 'source', '--version', 'publisher', '--source', 'a.nq', '--groups', '1.5', '--out', 'o' ])).toBe(2);
    expect(await main([ 'triples', '--mapping', 'other' ])).toBe(2);
    expect(await main([ 'queries', '--version', 'original', '--workload', 'w', '--items', 'i', '--out', 'o' ])).toBe(2);
    expect(await main([ 'queries', '--version', 'publisher', '--items', 'i', '--out', 'o' ])).toBe(2);
    expect(await main([ 'queries', '--version', 'publisher', '--workload', 'w', '--items', 'i' ])).toBe(2);
    expect(await main([ 'queries', '--version', 'publisher', '--workload', 'w', '--out', 'o' ])).toBe(2);
    expect(error).toHaveBeenCalledTimes(11);
    error.mockRestore();
  });

  it('reorganizes a source', async() => {
    const out = mkdtempSync(join(tmpdir(), 'main-'));
    expect(await main([ 'source', '--version', 'specialized', '--source', join(FIXTURES, 'ratingsite0.nq'),
      '--groups', '2', '--out', out ])).toBe(0);
    expect(readdirSync(out).sort()).toEqual([ 'items.tsv', 'products.tsv', 'ratingsite0-g0.nq' ]);
  });

  it('writes the mapped triples of files', async() => {
    const out = collect();
    expect(await main([ 'triples', '--mapping', 'none', join(FIXTURES, 'ratingsite0.nq') ], out.stream)).toBe(0);
    const lines = out.text().split('\n').filter(Boolean);
    expect([ lines.length, lines[0] ]).toEqual([ 11,
      '<http://www.ratingsite0.fr/RatingSite0> <http://www.w3.org/1999/02/22-rdf-syntax-ns#type> ' +
      `<${BSBM}RatingSite>` ]);
  });

  it('drops the owl:sameAs triples when mapping onto the publisher version', async() => {
    const folder = mkdtempSync(join(tmpdir(), 'publish-'));
    writeFileSync(join(folder, 'products.tsv'), '5\t2\n');
    writeFileSync(join(folder, 'a.nq'), `<${V}g0/Product5> <http://www.w3.org/2002/07/owl#sameAs> <${BSBM}Product5> <${V}g0/> .\n` +
      `<${V}g0/Offer1> <${BSBM}product> <${V}g0/Product5> <${V}g0/> .\n`);
    const out = collect();
    expect(await main([ 'triples', '--mapping', 'publish', '--products', join(folder, 'products.tsv'),
      join(folder, 'a.nq') ], out.stream)).toBe(0);
    expect(out.text()).toBe(`<${V}g0/Offer1> <${BSBM}product> <http://www.producer2.fr/Product5>\n`);
  });

  it('rewrites the queries of a workload with Windows line endings for a version', async() => {
    const folder = mkdtempSync(join(tmpdir(), 'queries-'));
    const workload = join(folder, 'workload.txt');
    writeFileSync(workload, readFileSync(join(FIXTURES, 'workload.txt'), 'utf8').replaceAll('\n', '\r\n'));
    writeFileSync(join(folder, 'vendor0.tsv'), 'http://www.vendor0.fr/Offer1\t0\nhttp://www.vendor0.fr/Offer2\t1\n');
    writeFileSync(join(folder, 'ratingsite0.tsv'), 'http://www.ratingsite0.fr/Review9\t0\n');
    writeFileSync(join(folder, 'products.tsv'), '5\t2\n6\t3\n');
    const items = [ '--items', join(folder, 'vendor0.tsv'), '--items', join(folder, 'ratingsite0.tsv') ];
    const specialized = join(folder, 'specialized');
    expect(await main([ 'queries', '--version', 'specialized', '--workload', workload, ...items,
      '--out', specialized ])).toBe(0);
    expect(readdirSync(specialized).sort()).toEqual([ 'q01-0.sparql', 'q02-3.sparql', 'q03-1.sparql', 'q04-0.sparql' ]);
    expect(readFileSync(join(specialized, 'q04-0.sparql'), 'utf8')).toBe([
      `PREFIX bsbm: <${BSBM}>`,
      'SELECT ?price WHERE {',
      '    <http://www.ratingsite0.fr/g0/Review9> bsbm:reviewFor ?p .',
      `    <${V}g0/Offer1> bsbm:price ?price .`,
      '}',
      '',
    ].join('\n'));
    const publisher = join(folder, 'publisher');
    expect(await main([ 'queries', '--version', 'publisher', '--workload', workload, ...items,
      '--products', join(folder, 'products.tsv'), '--out', publisher ])).toBe(0);
    expect(readFileSync(join(publisher, 'q01-0.sparql'), 'utf8')).toBe([
      `PREFIX bsbm: <${BSBM}>`,
      'PREFIX rdfs: <http://www.w3.org/2000/01/rdf-schema#>',
      'SELECT DISTINCT ?label ?feature WHERE {',
      '  <http://www.producer2.fr/Product5> rdfs:label ?label.',
      '  OPTIONAL {',
      '    <http://www.producer2.fr/Product5> bsbm:productFeature <http://www.catalog.fr/ProductFeature8>.',
      '    <http://www.catalog.fr/ProductFeature8> rdfs:label ?feature.',
      '  }',
      '}',
      '',
    ].join('\n'));
  });

  it('reads the groups of the items of several sources, failing on an item with two groups', () => {
    const folder = mkdtempSync(join(tmpdir(), 'items-'));
    writeFileSync(join(folder, 'a.tsv'), `${V}Offer1\t0\n${V}Offer2\t3\n`);
    writeFileSync(join(folder, 'b.tsv'), `${V}Offer1\t0\n`);
    writeFileSync(join(folder, 'c.tsv'), `${V}Offer2\t1\n`);
    expect(readItems([ join(folder, 'a.tsv'), join(folder, 'b.tsv') ]))
      .toEqual(new Map([ [ `${V}Offer1`, 0 ], [ `${V}Offer2`, 3 ] ]));
    expect(() => readItems([ join(folder, 'a.tsv'), join(folder, 'c.tsv') ]))
      .toThrow(`${V}Offer2 is in the groups 3 and 1`);
  });

  it('reorganizes a source from the command line', () => {
    const out = mkdtempSync(join(tmpdir(), 'cli-'));
    execFileSync('node', [ CLI, 'source', '--version', 'publisher', '--source', join(FIXTURES, 'vendor0.nq'),
      '--groups', '2', '--out', out ]);
    const products = execFileSync('node', [ CLI, 'triples', '--mapping', 'none', join(out, 'vendor0.nq') ]).toString();
    expect(products).toBe(`<${V}Vendor0> <http://www.w3.org/1999/02/22-rdf-syntax-ns#type> <${BSBM}Vendor>\n` +
      `<${V}Vendor0> <http://www.w3.org/2000/01/rdf-schema#label> "Shop"\n`);
  });
});
