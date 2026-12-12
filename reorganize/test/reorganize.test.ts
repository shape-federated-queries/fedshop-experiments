import { mkdtempSync, readdirSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';
import { reorganizeSource } from '../lib/reorganize.ts';
import type { Version } from '../lib/reorganize.ts';

const FIXTURES = join(import.meta.dirname, 'fixtures');
const PREFIXES: Record<string, string> = {
  'bsbm:': 'http://www4.wiwiss.fu-berlin.de/bizer/bsbm/v01/vocabulary/',
  'rdf:type': 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type',
  'rdfs:label': 'http://www.w3.org/2000/01/rdf-schema#label',
  'owl:sameAs': 'http://www.w3.org/2002/07/owl#sameAs',
  'v:': 'http://www.vendor0.fr/',
  'r:': 'http://www.ratingsite0.fr/',
  'p2:': 'http://www.producer2.fr/',
  'p3:': 'http://www.producer3.fr/',
  'c:': 'http://www.catalog.fr/',
  'pg0:': 'http://www.producers.fr/g0/',
  'pg1:': 'http://www.producers.fr/g1/',
};

/** An N-Quads line, its IRIs abbreviated with the prefixes above. */
function q(subject: string, predicate: string, object: string, graph: string): string {
  const iri = (term: string): string => {
    const prefix = Object.keys(PREFIXES).find(key => term.startsWith(key));
    return prefix ? `<${PREFIXES[prefix]}${term.slice(prefix.length)}>` : `<${term}>`;
  };
  return `${iri(subject)} ${iri(predicate)} ${object.startsWith('"') ? object : iri(object)} ${iri(graph)} .`;
}

/** Reorganizes a fixture with two producer groups, returning every output file as its sorted lines. */
async function reorganize(version: Version, shop: string): Promise<Record<string, string[]>> {
  const out = mkdtempSync(join(tmpdir(), 'reorganize-'));
  await reorganizeSource({ version, source: join(FIXTURES, `${shop}.nq`), groups: 2, out });
  return Object.fromEntries(readdirSync(out).sort().map(file =>
    [ file, readFileSync(join(out, file), 'utf8').split('\n').filter(Boolean).sort() ]));
}

describe('the specialized version', () => {
  it('splits a vendor by producer group, the copies with their offers, the vendor in every shard', async() => {
    expect(await reorganize('specialized', 'vendor0')).toEqual({
      'items.tsv': [ 'http://www.vendor0.fr/Offer1\t0', 'http://www.vendor0.fr/Offer2\t1' ],
      'products.tsv': [ '5\t2', '6\t3' ],
      'vendor0-g0.nq': [
        q('v:Vendor0', 'rdf:type', 'bsbm:Vendor', 'v:g0/'),
        q('v:Vendor0', 'rdfs:label', '"Shop"', 'v:g0/'),
        q('v:g0/Offer1', 'rdf:type', 'bsbm:Offer', 'v:g0/'),
        q('v:g0/Offer1', 'bsbm:price', '"10.5"^^<http://www.w3.org/2001/XMLSchema#double>', 'v:g0/'),
        q('v:g0/Offer1', 'bsbm:product', 'v:g0/Product5', 'v:g0/'),
        q('v:g0/Offer1', 'bsbm:vendor', 'v:Vendor0', 'v:g0/'),
        q('v:g0/Producer2', 'rdf:type', 'bsbm:Producer', 'v:g0/'),
        q('v:g0/Producer2', 'owl:sameAs', 'bsbm:Producer2', 'v:g0/'),
        q('v:g0/Product5', 'rdf:type', 'v:g0/ProductType7', 'v:g0/'),
        q('v:g0/Product5', 'rdf:type', 'bsbm:Product', 'v:g0/'),
        q('v:g0/Product5', 'rdfs:label', '"Phone"', 'v:g0/'),
        q('v:g0/Product5', 'owl:sameAs', 'bsbm:Product5', 'v:g0/'),
        q('v:g0/Product5', 'bsbm:producer', 'v:g0/Producer2', 'v:g0/'),
        q('v:g0/Product5', 'bsbm:productFeature', 'v:g0/ProductFeature8', 'v:g0/'),
        q('v:g0/ProductFeature8', 'rdfs:label', '"Feature"', 'v:g0/'),
        q('v:g0/ProductType7', 'rdf:type', 'bsbm:ProductType', 'v:g0/'),
        q('v:g0/ProductType7', 'owl:sameAs', 'bsbm:ProductType7', 'v:g0/'),
      ].sort(),
      // ProductType7 is used by a product of each group, so each shard has a copy of it.
      'vendor0-g1.nq': [
        q('v:Vendor0', 'rdf:type', 'bsbm:Vendor', 'v:g1/'),
        q('v:Vendor0', 'rdfs:label', '"Shop"', 'v:g1/'),
        q('v:g1/Offer2', 'rdf:type', 'bsbm:Offer', 'v:g1/'),
        q('v:g1/Offer2', 'bsbm:product', 'v:g1/Product6', 'v:g1/'),
        q('v:g1/Producer3', 'rdfs:label', '"Maker"', 'v:g1/'),
        q('v:g1/Product6', 'rdf:type', 'v:g1/ProductType7', 'v:g1/'),
        q('v:g1/Product6', 'bsbm:producer', 'v:g1/Producer3', 'v:g1/'),
        q('v:g1/ProductType7', 'rdf:type', 'bsbm:ProductType', 'v:g1/'),
        q('v:g1/ProductType7', 'owl:sameAs', 'bsbm:ProductType7', 'v:g1/'),
      ].sort(),
    });
  });

  it('puts a reviewer and the rating site in the shards of their reviews', async() => {
    expect(await reorganize('specialized', 'ratingsite0')).toEqual({
      'items.tsv': [ 'http://www.ratingsite0.fr/Review9\t0' ],
      'products.tsv': [ '5\t2' ],
      'ratingsite0-g0.nq': [
        q('r:Person4', 'rdf:type', 'bsbm:Person', 'r:g0/'),
        q('r:Person4', 'http://xmlns.com/foaf/0.1/name', '"Ann"', 'r:g0/'),
        q('r:RatingSite0', 'rdf:type', 'bsbm:RatingSite', 'r:g0/'),
        q('r:g0/Producer2', 'rdf:type', 'bsbm:Producer', 'r:g0/'),
        q('r:g0/Product5', 'rdfs:label', '"Phone"', 'r:g0/'),
        q('r:g0/Product5', 'owl:sameAs', 'bsbm:Product5', 'r:g0/'),
        q('r:g0/Product5', 'bsbm:producer', 'r:g0/Producer2', 'r:g0/'),
        q('r:g0/Review9', 'http://purl.org/dc/elements/1.1/title', '"Good"@en', 'r:g0/'),
        q('r:g0/Review9', 'http://purl.org/stuff/rev#reviewer', 'r:Person4', 'r:g0/'),
        q('r:g0/Review9', 'rdf:type', 'bsbm:Review', 'r:g0/'),
        q('r:g0/Review9', 'bsbm:reviewFor', 'r:g0/Product5', 'r:g0/'),
      ].sort(),
    });
  });
});

describe('the publisher version', () => {
  it('describes the catalogue entities once by their publisher, and the offers by group', async() => {
    expect(await reorganize('publisher', 'vendor0')).toEqual({
      'catalog.nq': [
        q('c:ProductFeature8', 'rdfs:label', '"Feature"', 'c:'),
        q('c:ProductType7', 'rdf:type', 'bsbm:ProductType', 'c:'),
      ],
      'producers-g0.nq': [
        q('p2:Producer2', 'rdf:type', 'bsbm:Producer', 'pg0:'),
        q('p2:Product5', 'rdf:type', 'c:ProductType7', 'pg0:'),
        q('p2:Product5', 'rdf:type', 'bsbm:Product', 'pg0:'),
        q('p2:Product5', 'rdfs:label', '"Phone"', 'pg0:'),
        q('p2:Product5', 'bsbm:producer', 'p2:Producer2', 'pg0:'),
        q('p2:Product5', 'bsbm:productFeature', 'c:ProductFeature8', 'pg0:'),
      ].sort(),
      'producers-g1.nq': [
        q('p3:Producer3', 'rdfs:label', '"Maker"', 'pg1:'),
        q('p3:Product6', 'rdf:type', 'c:ProductType7', 'pg1:'),
        q('p3:Product6', 'bsbm:producer', 'p3:Producer3', 'pg1:'),
      ].sort(),
      'items.tsv': [ 'http://www.vendor0.fr/Offer1\t0', 'http://www.vendor0.fr/Offer2\t1' ],
      'products.tsv': [ '5\t2', '6\t3' ],
      'vendor0-g0.nq': [
        q('v:g0/Offer1', 'rdf:type', 'bsbm:Offer', 'v:g0/'),
        q('v:g0/Offer1', 'bsbm:price', '"10.5"^^<http://www.w3.org/2001/XMLSchema#double>', 'v:g0/'),
        q('v:g0/Offer1', 'bsbm:product', 'p2:Product5', 'v:g0/'),
        q('v:g0/Offer1', 'bsbm:vendor', 'v:Vendor0', 'v:g0/'),
      ].sort(),
      'vendor0-g1.nq': [
        q('v:g1/Offer2', 'rdf:type', 'bsbm:Offer', 'v:g1/'),
        q('v:g1/Offer2', 'bsbm:product', 'p3:Product6', 'v:g1/'),
      ].sort(),
      'vendor0.nq': [
        q('v:Vendor0', 'rdf:type', 'bsbm:Vendor', 'v:'),
        q('v:Vendor0', 'rdfs:label', '"Shop"', 'v:'),
      ],
    });
  });

  it('keeps the reviewers with the rating site, and the reviews by group', async() => {
    expect(await reorganize('publisher', 'ratingsite0')).toEqual({
      'producers-g0.nq': [
        q('p2:Producer2', 'rdf:type', 'bsbm:Producer', 'pg0:'),
        q('p2:Product5', 'rdfs:label', '"Phone"', 'pg0:'),
        q('p2:Product5', 'bsbm:producer', 'p2:Producer2', 'pg0:'),
      ].sort(),
      'items.tsv': [ 'http://www.ratingsite0.fr/Review9\t0' ],
      'products.tsv': [ '5\t2' ],
      'ratingsite0-g0.nq': [
        q('r:g0/Review9', 'http://purl.org/dc/elements/1.1/title', '"Good"@en', 'r:g0/'),
        q('r:g0/Review9', 'http://purl.org/stuff/rev#reviewer', 'r:Person4', 'r:g0/'),
        q('r:g0/Review9', 'rdf:type', 'bsbm:Review', 'r:g0/'),
        q('r:g0/Review9', 'bsbm:reviewFor', 'p2:Product5', 'r:g0/'),
      ].sort(),
      'ratingsite0.nq': [
        q('r:Person4', 'rdf:type', 'bsbm:Person', 'r:'),
        q('r:Person4', 'http://xmlns.com/foaf/0.1/name', '"Ann"', 'r:'),
        q('r:RatingSite0', 'rdf:type', 'bsbm:RatingSite', 'r:'),
      ].sort(),
    });
  });
});
