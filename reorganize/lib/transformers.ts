import type * as RDF from '@rdfjs/types';
import { DataFactory } from 'rdf-data-factory';
import type { IFragmentationStrategy, IQuadSink, IQuadTransformer } from 'rdf-dataset-fragmenter';
import {
  CATALOG_GRAPH, OWL_SAME_AS, canonicalIri, isCatalogueKind, parseLocal, producerGroup, producersGraph, shardGraph,
  shardIri, shopGraph,
} from './iri.ts';
import type { LocalEntity } from './iri.ts';
import type { SourceIndex } from './source-index.ts';

const DF = new DataFactory();

/**
 * The specialized version of one original source (MODEL.md): every quad goes to the source of each producer group
 * its subject belongs to, where the entities of the groups (offers, reviews and the copies of catalogue entities) are
 * named with the segment `g<group>/`, while the shop and its reviewers keep their names.
 */
export class SpecializeTransformer implements IQuadTransformer {
  private readonly index: SourceIndex;

  public constructor(index: SourceIndex) {
    this.index = index;
  }

  public transform(quad: RDF.Quad): RDF.Quad[] {
    const subject = this.index.local(quad.subject);
    return this.index.groupsOf(quad.subject.value, subject).map(group => DF.quad(
      this.name(quad.subject, group),
      quad.predicate,
      this.name(quad.object, group),
      DF.namedNode(shardGraph(this.index.shop, group)),
    ));
  }

  private name<T extends RDF.Term>(term: T, group: number): T | RDF.NamedNode {
    const entity = term.termType === 'NamedNode' ? parseLocal(term.value) : undefined;
    return entity && isGrouped(entity) ? DF.namedNode(shardIri(entity, group)) : term;
  }
}

/**
 * The publisher version of one original source (MODEL.md): the copies of catalogue entities get their canonical
 * IRIs and go to the source of their publisher (the host of the producers of their group, or the catalogue),
 * without their `owl:sameAs` links;
 * offers and reviews go to the source of their group, and the shop and its reviewers to the shop's source.
 */
export class PublisherTransformer implements IQuadTransformer {
  private readonly index: SourceIndex;

  public constructor(index: SourceIndex) {
    this.index = index;
  }

  public transform(quad: RDF.Quad): RDF.Quad[] {
    const subject = this.index.local(quad.subject);
    if (quad.predicate.value === OWL_SAME_AS) {
      return [];
    }
    return [ DF.quad(
      this.name(quad.subject as RDF.NamedNode, subject),
      quad.predicate,
      quad.object.termType === 'NamedNode' ? this.nameObject(quad.object) : quad.object,
      DF.namedNode(this.graph(quad.subject.value, subject)),
    ) ];
  }

  private graph(iri: string, entity: LocalEntity): string {
    switch (entity.kind) {
      case 'Offer':
      case 'Review':
        return shardGraph(entity.shop, this.groupOf(iri, entity));
      case 'Product':
        return producersGraph(producerGroup(this.index.producerOf(entity.number), this.index.groups));
      case 'Producer':
        return producersGraph(producerGroup(entity.number, this.index.groups));
      case 'ProductType':
      case 'ProductFeature':
        return CATALOG_GRAPH;
      default:
        return shopGraph(entity.shop);
    }
  }

  private nameObject(term: RDF.NamedNode): RDF.NamedNode {
    const entity = parseLocal(term.value);
    return entity ? this.name(term, entity) : term;
  }

  private name(term: RDF.NamedNode, entity: LocalEntity): RDF.NamedNode {
    if (isCatalogueKind(entity.kind)) {
      return DF.namedNode(canonicalIri(entity.kind, entity.number, product => this.index.producerOf(product)));
    }
    if (entity.kind === 'Offer' || entity.kind === 'Review') {
      return DF.namedNode(shardIri(entity, this.groupOf(term.value, entity)));
    }
    return term;
  }

  private groupOf(iri: string, entity: LocalEntity): number {
    return this.index.groupsOf(iri, entity)[0] as number;
  }
}

/** Sends every quad to the document named by its graph, the source it belongs to. */
export class GraphStrategy implements IFragmentationStrategy {
  public async fragment(quads: RDF.Stream, sink: IQuadSink): Promise<void> {
    for await (const quad of quads as unknown as AsyncIterable<RDF.Quad>) {
      await sink.push(quad.graph.value, quad);
    }
  }
}

function isGrouped(entity: LocalEntity): boolean {
  return entity.kind !== 'Vendor' && entity.kind !== 'RatingSite' && entity.kind !== 'Person';
}
