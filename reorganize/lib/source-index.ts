import type * as RDF from '@rdfjs/types';
import { BSBM, REV_REVIEWER, RDF_TYPE, OWL_SAME_AS, parseCatalogue, parseLocal, producerGroup } from './iri.ts';
import type { LocalEntity } from './iri.ts';

const PRODUCER = `${BSBM}producer`;
const PRODUCT = `${BSBM}product`;
const REVIEW_FOR = `${BSBM}reviewFor`;
const PRODUCT_FEATURE = `${BSBM}productFeature`;

/**
 * What the reorganization needs to know about one original source, read in a first pass over it: the producer of
 * every product it holds a copy of, the product of every offer and review, and the reviewer of every review. From
 * these follow the producer groups of every entity of the source.
 */
export class SourceIndex {
  public readonly shop: string;
  public readonly groups: number;
  private readonly producerOfProduct = new Map<number, number>();
  private readonly productOfItem = new Map<string, number>();
  private readonly productsUsing = new Map<string, Set<number>>();
  private readonly reviewsOf = new Map<string, Set<string>>();

  public constructor(shop: string, groups: number) {
    this.shop = shop;
    this.groups = groups;
  }

  /** Indexes a source from its quads, checking that it only names entities in its own authority. */
  public static async read(shop: string, groups: number, quads: AsyncIterable<RDF.Quad>): Promise<SourceIndex> {
    const index = new SourceIndex(shop, groups);
    for await (const quad of quads) {
      index.add(quad);
    }
    return index;
  }

  public add(quad: RDF.Quad): void {
    const subject = this.local(quad.subject);
    const predicate = quad.predicate.value;
    if (predicate === OWL_SAME_AS) {
      // A copy is linked to the catalogue entity of the same kind and number: the products are matched by number.
      const target = parseCatalogue(quad.object.value);
      if (!target || target.kind !== subject.kind || target.number !== subject.number) {
        throw new Error(`${quad.subject.value} owl:sameAs ${quad.object.value}: not its catalogue entity`);
      }
      return;
    }
    const object = quad.object.termType === 'NamedNode' ? parseLocal(quad.object.value) : undefined;
    if (object && object.shop !== this.shop) {
      throw new Error(`${quad.object.value} is not in the authority of ${this.shop}`);
    }
    if (subject.kind === 'Product' && predicate === PRODUCER && object?.kind === 'Producer') {
      this.producerOfProduct.set(subject.number, object.number);
    } else if ((predicate === PRODUCT || predicate === REVIEW_FOR) && object?.kind === 'Product') {
      this.productOfItem.set(quad.subject.value, object.number);
    } else if (subject.kind === 'Product' && (predicate === RDF_TYPE || predicate === PRODUCT_FEATURE) && object) {
      add(this.productsUsing, quad.object.value, subject.number);
    } else if (predicate === REV_REVIEWER && object?.kind === 'Person') {
      add(this.reviewsOf, quad.object.value, quad.subject.value);
    }
  }

  /** The entity a subject names, which must be an entity of this source. */
  public local(term: RDF.Term): LocalEntity {
    const entity = term.termType === 'NamedNode' ? parseLocal(term.value) : undefined;
    if (!entity || entity.shop !== this.shop) {
      throw new Error(`${term.value} is not an entity of ${this.shop}`);
    }
    return entity;
  }

  /** The producer of a product the source holds a copy of. */
  public producerOf(product: number): number {
    const producer = this.producerOfProduct.get(product);
    if (producer === undefined) {
      throw new Error(`${this.shop} has no producer for Product${product}`);
    }
    return producer;
  }

  /** The product of an offer or a review. */
  public productOf(item: string): number {
    const product = this.productOfItem.get(item);
    if (product === undefined) {
      throw new Error(`${item} has no product`);
    }
    return product;
  }

  /** Every (product, producer) pair of the source, by product. */
  public products(): [number, number][] {
    return [ ...this.producerOfProduct ].sort(([ a ], [ b ]) => a - b);
  }

  /** Every (offer or review, group) pair of the source, by original IRI: the groups of the constants of queries. */
  public items(): [string, number][] {
    return [ ...this.productOfItem.keys() ].sort().map(item => [ item, this.groupOfProduct(this.productOf(item)) ]);
  }

  /**
   * The producer groups an entity of the source belongs to, in increasing order:
   * - an offer or a review, the group of its product; a product or a producer, its own;
   * - a product type or feature, those of the products using it; a reviewer, those of their reviews (an error when
   *   there is none, since its quads would belong to no source);
   * - the shop itself, those of all its offers and reviews, or group 0 when it has none.
   */
  public groupsOf(iri: string, entity: LocalEntity): number[] {
    switch (entity.kind) {
      case 'Offer':
      case 'Review':
        return [ this.groupOfProduct(this.productOf(iri)) ];
      case 'Product':
        return [ this.groupOfProduct(entity.number) ];
      case 'Producer':
        return [ producerGroup(entity.number, this.groups) ];
      case 'ProductType':
      case 'ProductFeature':
        return used(iri, [ ...this.productsUsing.get(iri) ?? [] ].map(product => this.groupOfProduct(product)));
      case 'Person':
        return used(iri, [ ...this.reviewsOf.get(iri) ?? [] ].map(review => this.groupOfProduct(this.productOf(review))));
      default: {
        const all = sorted([ ...this.productOfItem.values() ].map(product => this.groupOfProduct(product)));
        return all.length > 0 ? all : [ 0 ];
      }
    }
  }

  private groupOfProduct(product: number): number {
    return producerGroup(this.producerOf(product), this.groups);
  }
}

function add<K, V>(map: Map<K, Set<V>>, key: K, value: V): void {
  const values = map.get(key);
  if (values) {
    values.add(value);
  } else {
    map.set(key, new Set([ value ]));
  }
}

/** The groups of an entity that only exists through the entities using it, which must use it at least once. */
function used(iri: string, groups: number[]): number[] {
  if (groups.length === 0) {
    throw new Error(`${iri} is used by no product or review of its source`);
  }
  return sorted(groups);
}

function sorted(groups: number[]): number[] {
  return [ ...new Set(groups) ].sort((a, b) => a - b);
}
