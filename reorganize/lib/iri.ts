/**
 * The IRIs of FedShop and of its two derived versions (MODEL.md). An original source names every entity it describes
 * in its own authority, `http://www.vendor0.fr/Offer12`; the catalogue names its entities in the BSBM vocabulary.
 */

export const BSBM = 'http://www4.wiwiss.fu-berlin.de/bizer/bsbm/v01/vocabulary/';
export const RDF_TYPE = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type';
export const OWL_SAME_AS = 'http://www.w3.org/2002/07/owl#sameAs';
export const REV_REVIEWER = 'http://purl.org/stuff/rev#reviewer';

/** The kinds of entities of the catalogue, of which every source holds copies. */
export const CATALOGUE_KINDS = [ 'Product', 'ProductType', 'ProductFeature', 'Producer' ] as const;
export type CatalogueKind = typeof CATALOGUE_KINDS[number];
/** The kinds of entities a shop describes about itself, which stay outside the producer groups. */
export const SHOP_KINDS = [ 'Vendor', 'RatingSite', 'Person' ] as const;
/** The kinds of entities a shop publishes per product. */
export const ITEM_KINDS = [ 'Offer', 'Review' ] as const;
export type Kind = CatalogueKind | typeof SHOP_KINDS[number] | typeof ITEM_KINDS[number];
const KINDS: readonly string[] = [ ...CATALOGUE_KINDS, ...SHOP_KINDS, ...ITEM_KINDS ];

/** An entity of an original source. */
export interface LocalEntity {
  /** The source, `vendor0` or `ratingsite12`. */
  shop: string;
  kind: Kind;
  number: number;
}

const LOCAL = /^http:\/\/www\.((?:vendor|ratingsite)\d+)\.fr\/([A-Za-z]+)(\d+)$/u;
const CATALOGUE = new RegExp(`^${BSBM.replaceAll('.', '\\.')}(Product|ProductType|ProductFeature|Producer)(\\d+)$`, 'u');

/** The entity an IRI of an original source names, or undefined for any other IRI. */
export function parseLocal(iri: string): LocalEntity | undefined {
  const match = LOCAL.exec(iri);
  if (!match) {
    return undefined;
  }
  const [ , shop, kind, number ] = match as unknown as [string, string, string, string];
  if (!KINDS.includes(kind)) {
    throw new Error(`unknown kind of entity ${iri}`);
  }
  return { shop, kind: kind as Kind, number: Number(number) };
}

/** The catalogue entity a BSBM vocabulary IRI names (`bsbm:Product12`), or undefined for any other IRI. */
export function parseCatalogue(iri: string): { kind: CatalogueKind; number: number } | undefined {
  const match = CATALOGUE.exec(iri);
  if (!match) {
    return undefined;
  }
  return { kind: match[1] as CatalogueKind, number: Number(match[2]) };
}

export function isCatalogueKind(kind: Kind): kind is CatalogueKind {
  return (CATALOGUE_KINDS as readonly string[]).includes(kind);
}

/** The group of a producer among `groups` groups. */
export function producerGroup(producer: number, groups: number): number {
  return producer % groups;
}

/** The graph, and name, of an original source. */
export function shopGraph(shop: string): string {
  return `http://www.${shop}.fr/`;
}

/** The graph of the source of the entities of group `group` of a shop. */
export function shardGraph(shop: string, group: number): string {
  return `http://www.${shop}.fr/g${group}/`;
}

/** The name of an entity in the source of its group (specialized and publisher versions). */
export function shardIri(entity: LocalEntity, group: number): string {
  return `${shardGraph(entity.shop, group)}${entity.kind}${entity.number}`;
}

/** The original name of an entity: the inverse of `shardIri`, the identity on any other IRI. */
export function unshard(iri: string): string {
  return iri.replace(/^(http:\/\/www\.(?:vendor|ratingsite)\d+\.fr\/)g\d+\//u, '$1');
}

/** The authority in which a producer names itself and its products. */
export function producerAuthority(producer: number): string {
  return `http://www.producer${producer}.fr/`;
}

/**
 * The graph of the source hosting the producers of a group and their products. FedShop200 has 3,899 producers, so
 * one source per producer would make a federation of thousands of sources; the producers are hosted by group,
 * aligned with the shards of the shops, and keep their own authority.
 */
export function producersGraph(group: number): string {
  return `http://www.producers.fr/g${group}/`;
}

export const CATALOG_GRAPH = 'http://www.catalog.fr/';

/**
 * The canonical IRI of a catalogue entity in the publisher version. A product is named in the authority of its
 * producer, which `producerOf` gives.
 */
export function canonicalIri(kind: CatalogueKind, number: number, producerOf: (product: number) => number): string {
  switch (kind) {
    case 'Product':
      return `${producerAuthority(producerOf(number))}Product${number}`;
    case 'Producer':
      return `${producerAuthority(number)}Producer${number}`;
    default:
      return `${CATALOG_GRAPH}${kind}${number}`;
  }
}
