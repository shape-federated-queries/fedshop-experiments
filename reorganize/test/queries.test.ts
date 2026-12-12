import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';
import { publishQuery, specializeQuery, splitWorkload } from '../lib/queries.ts';

const WORKLOAD = readFileSync(join(import.meta.dirname, 'fixtures', 'workload.txt'), 'utf8');
const ITEMS = new Map([
  [ 'http://www.vendor0.fr/Offer1', 0 ],
  [ 'http://www.vendor0.fr/Offer2', 1 ],
  [ 'http://www.ratingsite0.fr/Review9', 0 ],
]);
const PRODUCERS = new Map([ [ 5, 2 ], [ 6, 3 ] ]);
const BSBM = 'PREFIX bsbm: <http://www4.wiwiss.fu-berlin.de/bizer/bsbm/v01/vocabulary/>';
const P = `${BSBM} PREFIX owl: <http://www.w3.org/2002/07/owl#> `;

function instance(name: string): string {
  return splitWorkload(WORKLOAD).find(query => query.name === name)!.text;
}

describe('splitWorkload', () => {
  it('splits the instances, named as in FedShop', () => {
    expect(splitWorkload(`\uFEFF${WORKLOAD}`).map(query => query.name))
      .toEqual([ 'q01/instance_0', 'q02/instance_3', 'q03/instance_1', 'q04/instance_0' ]);
    expect(instance('q04/instance_0')).toBe([
      BSBM,
      'SELECT ?price WHERE {',
      '    <http://www.ratingsite0.fr/Review9> bsbm:reviewFor ?p .',
      '    <http://www.vendor0.fr/Offer1> bsbm:price ?price .',
      '}',
    ].join('\n'));
  });

  it('rejects a text without instances', () => {
    expect(() => splitWorkload('SELECT * WHERE { ?s ?p ?o }')).toThrow('no query instance in the workload');
  });
});

describe('specializeQuery', () => {
  it('names the offers and reviews by their group, leaving the rest of the text as it is', () => {
    expect(specializeQuery(instance('q04/instance_0'), ITEMS)).toBe([
      BSBM,
      'SELECT ?price WHERE {',
      '    <http://www.ratingsite0.fr/g0/Review9> bsbm:reviewFor ?p .',
      '    <http://www.vendor0.fr/g0/Offer1> bsbm:price ?price .',
      '}',
    ].join('\n'));
    expect(specializeQuery(instance('q01/instance_0'), ITEMS)).toBe(instance('q01/instance_0'));
  });

  it('rejects an offer of no known group', () => {
    expect(() => specializeQuery('SELECT * WHERE { <http://www.vendor3.fr/Offer4> ?p ?o }', ITEMS))
      .toThrow('no group for the constant <http://www.vendor3.fr/Offer4>');
  });
});

describe('publishQuery', () => {
  it('replaces the copies linked to a catalogue constant by its canonical IRI, also in an OPTIONAL', () => {
    expect(publishQuery(instance('q01/instance_0'), ITEMS, PRODUCERS)).toBe([
      BSBM,
      'PREFIX rdfs: <http://www.w3.org/2000/01/rdf-schema#>',
      'SELECT DISTINCT ?label ?feature WHERE {',
      '  <http://www.producer2.fr/Product5> rdfs:label ?label.',
      '  OPTIONAL {',
      '    <http://www.producer2.fr/Product5> bsbm:productFeature <http://www.catalog.fr/ProductFeature8>.',
      '    <http://www.catalog.fr/ProductFeature8> rdfs:label ?feature.',
      '  }',
      '}',
    ].join('\n'));
  });

  it('keeps every variable of SELECT * projected, a linked one bound to the variable it is merged with', () => {
    expect(publishQuery(instance('q02/instance_3'), ITEMS, PRODUCERS)).toBe([
      BSBM,
      'SELECT DISTINCT ?productURI (?productURI AS ?ProductXYZ) WHERE ' +
      '{ <http://www.vendor0.fr/g1/Offer2> bsbm:product ?productURI. }',
    ].join('\n'));
  });

  it('keeps a projected variable bound to a constant projected, and maps it in ORDER BY', () => {
    expect(publishQuery(instance('q03/instance_1'), ITEMS, PRODUCERS)).toBe([
      BSBM,
      'SELECT (<http://www.producer3.fr/Producer3> AS ?localProducer) ?offer WHERE {',
      '  ?product bsbm:producer <http://www.producer3.fr/Producer3>.',
      '  ?offer bsbm:product ?product.',
      '}',
      'ORDER BY (<http://www.producer3.fr/Producer3>) (?offer)',
    ].join('\n'));
  });

  it('names the offers and reviews as the specialized version does', () => {
    expect(publishQuery(instance('q04/instance_0'), ITEMS, PRODUCERS)).toBe([
      BSBM,
      'SELECT ?price WHERE {',
      '  <http://www.ratingsite0.fr/g0/Review9> bsbm:reviewFor ?p.',
      '  <http://www.vendor0.fr/g0/Offer1> bsbm:price ?price.',
      '}',
    ].join('\n'));
  });

  it('merges the copies linked to one catalogue variable, and maps the catalogue IRIs of filters', () => {
    expect(publishQuery(`${P}SELECT ?a WHERE { ?a bsbm:productFeature ?f1 . ?f1 owl:sameAs ?f . ` +
      '?b bsbm:productFeature ?f2 . ?f2 owl:sameAs ?f . ?b owl:sameAs bsbm:Product6 . FILTER(?a != bsbm:Product6) }',
    ITEMS, PRODUCERS)).toBe([
      BSBM,
      'SELECT ?a WHERE {',
      '  ?a bsbm:productFeature ?f.',
      '  <http://www.producer3.fr/Product6> bsbm:productFeature ?f.',
      '  FILTER(?a != <http://www.producer3.fr/Product6>)',
      '}',
    ].join('\n'));
  });

  it('binds a chain of links to its constant, and projects the predicate variables of SELECT *', () => {
    expect(publishQuery(`${P}SELECT * WHERE { ?x owl:sameAs ?y . ?y owl:sameAs bsbm:Product5 . ?x ?p ?o }`,
      ITEMS, PRODUCERS)).toBe('SELECT (<http://www.producer2.fr/Product5> AS ?x) ' +
      '(<http://www.producer2.fr/Product5> AS ?y) ?p ?o WHERE { <http://www.producer2.fr/Product5> ?p ?o. }');
  });

  it('keeps a projected variable of a class, maps projected expressions, and ignores a repeated link', () => {
    expect(publishQuery(`${P}SELECT (bsbm:Product5 AS ?c) ?o WHERE { ?o owl:sameAs ?l . ?o owl:sameAs ?l . ` +
      '?o bsbm:productPropertyNumeric1 3 }', ITEMS, PRODUCERS)).toBe([
      BSBM,
      'SELECT (<http://www.producer2.fr/Product5> AS ?c) ?o WHERE { ?o bsbm:productPropertyNumeric1 3 . }',
    ].join('\n'));
  });

  it.each([
    [ 'a projected variable bound in an OPTIONAL only',
      'SELECT ?l WHERE { ?o bsbm:product ?x . OPTIONAL { ?o bsbm:product ?l . ?l owl:sameAs bsbm:Product5 } }',
      '?l is projected, but bound to <http://www.producer2.fr/Product5> in a nested pattern only' ],
    [ 'a variable bound to two constants',
      'SELECT ?o WHERE { ?o bsbm:product ?l . ?l owl:sameAs bsbm:Product5 . ?l owl:sameAs bsbm:Product6 }',
      '?l is the same entity as <http://www.producer2.fr/Product5> and <http://www.producer3.fr/Product6>' ],
    [ 'two constants linked through a variable',
      'SELECT ?o WHERE { ?a owl:sameAs bsbm:Product5 . ?b owl:sameAs bsbm:Product6 . ?a owl:sameAs ?c . ' +
      '?b owl:sameAs ?c }',
      '?c is the same entity as <http://www.producer2.fr/Product5> and <http://www.producer3.fr/Product6>' ],
    [ 'a link to an IRI outside the catalogue', 'SELECT ?o WHERE { ?o owl:sameAs <http://example.org/x> }',
      'owl:sameAs to http://example.org/x, which is not a catalogue entity' ],
    [ 'a link from a constant', 'SELECT ?o WHERE { bsbm:Product5 owl:sameAs ?o }',
      'owl:sameAs from http://www4.wiwiss.fu-berlin.de/bizer/bsbm/v01/vocabulary/Product5, which is not a variable' ],
    [ 'a product of no known producer', 'SELECT ?o WHERE { ?o owl:sameAs bsbm:Product7 }',
      'no producer for Product7' ],
    [ 'a query other than SELECT', 'ASK { ?o owl:sameAs bsbm:Product5 }', 'only SELECT queries are rewritten' ],
  ])('rejects %s', (_, query, message) => {
    expect(() => publishQuery(`${P}${query}`, ITEMS, PRODUCERS)).toThrow(message);
  });
});
