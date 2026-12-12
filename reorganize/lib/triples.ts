import { readFileSync } from 'node:fs';
import type { Writable } from 'node:stream';
import type * as RDF from '@rdfjs/types';
import { QuadSourceFile } from 'rdf-dataset-fragmenter';
import { OWL_SAME_AS, canonicalIri, isCatalogueKind, parseLocal, unshard } from './iri.ts';

const XSD_STRING = 'http://www.w3.org/2001/XMLSchema#string';

/** A term in N-Triples: the same term always has the same text, so unions compare as sorted lines. */
export function ntriples(term: RDF.Term): string {
  switch (term.termType) {
    case 'NamedNode':
      return `<${term.value}>`;
    case 'BlankNode':
      return `_:${term.value}`;
    case 'Literal': {
      const text = `"${term.value.replaceAll('\\', '\\\\').replaceAll('"', '\\"').replaceAll('\n', '\\n')
        .replaceAll('\r', '\\r')}"`;
      if (term.language) {
        return `${text}@${term.language}`;
      }
      return term.datatype.value === XSD_STRING ? text : `${text}^^<${term.datatype.value}>`;
    }
    default:
      throw new Error(`unexpected ${term.termType} in a triple`);
  }
}

/**
 * How the triples of a version are mapped before comparing unions (MODEL.md, the invariants):
 * - `none`, as they are;
 * - `unshard`, without the segment `g<group>/` (specialized onto original);
 * - `publish`, the copies of catalogue entities to their canonical IRIs and without `owl:sameAs` (specialized onto
 *   publisher).
 */
export const MAPPINGS = [ 'none', 'unshard', 'publish' ] as const;
export type Mapping = typeof MAPPINGS[number];

/** Reads `products.tsv` files (product, producer per line) into one map, failing on a product with two producers. */
export function readProducts(paths: string[]): Map<number, number> {
  const producers = new Map<number, number>();
  for (const path of paths) {
    for (const line of readFileSync(path, 'utf8').split('\n').filter(Boolean)) {
      const [ product, producer ] = line.split('\t').map(Number) as [number, number];
      const known = producers.get(product);
      if (known !== undefined && known !== producer) {
        throw new Error(`Product${product} has the producers ${known} and ${producer}`);
      }
      producers.set(product, producer);
    }
  }
  return producers;
}

/** Reads `items.tsv` files (offer or review IRI, group per line) into one map, failing on an item with two groups. */
export function readItems(paths: string[]): Map<string, number> {
  const groups = new Map<string, number>();
  for (const path of paths) {
    for (const line of readFileSync(path, 'utf8').split('\n').filter(Boolean)) {
      const [ item, group ] = line.split('\t') as [string, string];
      const known = groups.get(item);
      if (known !== undefined && known !== Number(group)) {
        throw new Error(`${item} is in the groups ${known} and ${group}`);
      }
      groups.set(item, Number(group));
    }
  }
  return groups;
}

/** The mapped triple of a quad, in N-Triples without its final dot, or undefined when the mapping drops it. */
export function mapTriple(quad: RDF.Quad, mapping: Mapping, producers: Map<number, number>): string | undefined {
  if (mapping === 'publish' && quad.predicate.value === OWL_SAME_AS) {
    return undefined;
  }
  const map = (term: RDF.Term): string => {
    if (term.termType !== 'NamedNode' || mapping === 'none') {
      return ntriples(term);
    }
    const original = unshard(term.value);
    if (mapping === 'unshard') {
      return `<${original}>`;
    }
    const entity = parseLocal(original);
    if (!entity || !isCatalogueKind(entity.kind)) {
      return ntriples(term);
    }
    return `<${canonicalIri(entity.kind, entity.number, (product) => {
      const producer = producers.get(product);
      if (producer === undefined) {
        throw new Error(`no producer for Product${product}`);
      }
      return producer;
    })}>`;
  };
  return `${map(quad.subject)} ${map(quad.predicate)} ${map(quad.object)}`;
}

/** Writes the mapped triples of N-Quads files, one per line, in the order of the files. */
export async function writeTriples(
  files: string[], mapping: Mapping, producers: Map<number, number>, out: Writable,
): Promise<void> {
  for (const file of files) {
    for await (const quad of new QuadSourceFile({ filePath: file }).getQuads() as unknown as AsyncIterable<RDF.Quad>) {
      const triple = mapTriple(quad, mapping, producers);
      if (triple !== undefined && !out.write(`${triple}\n`)) {
        await new Promise(resolve => out.once('drain', resolve));
      }
    }
  }
}
