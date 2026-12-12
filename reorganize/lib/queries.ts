import { DataFactory } from 'rdf-data-factory';
import { Generator, Parser } from 'sparqljs';
import type * as SparqlJs from 'sparqljs';
import { OWL_SAME_AS, canonicalIri, parseCatalogue, parseLocal, shardIri } from './iri.ts';

const DF = new DataFactory();
const HEADER = /^==> .*\/(q\d+)\/instance_(\d+)\/injected\.sparql <==$/mu;

/** A query instance of the FedShop workload. */
export interface QueryInstance {
  /** `q01/instance_0`, as in FedShop. */
  name: string;
  text: string;
}

/** Splits the FedShop workload (`fedshop-workload.txt`: the instances, each after a `==> <path> <==` line). */
export function splitWorkload(workload: string): QueryInstance[] {
  const parts = workload.replace(/^\uFEFF/u, '').split(HEADER);
  const instances: QueryInstance[] = [];
  // The split gives the text before the first header, then three parts per instance: template, number and text.
  for (let index = 1; index < parts.length; index += 3) {
    instances.push({ name: `${parts[index]}/instance_${parts[index + 1]}`, text: parts[index + 2]!.trim() });
  }
  if (instances.length === 0) {
    throw new Error('no query instance in the workload');
  }
  return instances;
}

/**
 * The query in the specialized version: every offer and review it names gets the name of its group, which `items`
 * gives by original IRI. Nothing else changes, not even the layout of the text.
 */
export function specializeQuery(text: string, items: Map<string, number>): string {
  return text.replace(/<(http:\/\/www\.(?:vendor|ratingsite)\d+\.fr\/(?:Offer|Review)\d+)>/gu, (_, iri: string) => {
    const group = items.get(iri);
    if (group === undefined) {
      throw new Error(`no group for the constant <${iri}>`);
    }
    return `<${shardIri(parseLocal(iri)!, group)}>`;
  });
}


/**
 * The query in the publisher version (MODEL.md), rewritten on its syntax tree. Each copy is now its catalogue
 * entity, so:
 * - its offers and reviews are named as in the specialized version;
 * - the patterns `?l owl:sameAs c` and `?l owl:sameAs ?x` are removed; the variables they link name one entity and
 *   become one variable, or the canonical IRI of c when the entity is a catalogue constant c;
 * - every other catalogue IRI of the query (in a filter, say) becomes its canonical IRI;
 * - a replaced variable that the query projects (explicitly or with `*`) is still projected, as `(<value> AS ?v)`,
 *   so the answers have the same variables. It throws when that would bind a variable that the original query
 *   leaves unbound: a variable replaced by a constant from a nested pattern (an OPTIONAL, say).
 */
export function publishQuery(text: string, items: Map<string, number>, producers: Map<number, number>): string {
  const query = new Parser().parse(specializeQuery(text, items));
  if (query.type !== 'query' || query.queryType !== 'SELECT') {
    throw new Error('only SELECT queries are rewritten');
  }
  const canonical = (iri: string): string | undefined => {
    const entity = parseCatalogue(iri);
    return entity && canonicalIri(entity.kind, entity.number, (product) => {
      const producer = producers.get(product);
      if (producer === undefined) {
        throw new Error(`no producer for Product${product}`);
      }
      return producer;
    });
  };
  const links = new Links();
  const scope: string[] = [];
  removeSameAs(query.where!, links, scope, canonical, false);
  const wildcard = query.variables.length === 1 && (query.variables[0] as SparqlJs.Wildcard).termType === 'Wildcard';
  const projection: (SparqlJs.VariableTerm | SparqlJs.VariableExpression)[] = wildcard ?
    scope.map(name => DF.variable(name)) :
    query.variables as (SparqlJs.VariableTerm | SparqlJs.VariableExpression)[];
  const projected = projection.filter((variable): variable is SparqlJs.VariableTerm => 'termType' in variable)
    .map(variable => variable.value);
  const replacement = links.replacements(projected);
  const substitute = <T>(node: T): T => {
    if (Array.isArray(node)) {
      return node.map(substitute) as T;
    }
    if (node && typeof node === 'object') {
      const term = node as unknown as SparqlJs.Term;
      if (term.termType === 'Variable') {
        return (replacement.get(term.value) ?? node) as T;
      }
      if (term.termType === 'NamedNode') {
        const iri = canonical(term.value);
        return (iri ? DF.namedNode(iri) : node) as T;
      }
      if (term.termType) {
        return node;
      }
      return Object.fromEntries(Object.entries(node).map(([ key, value ]) => [ key, substitute(value) ])) as T;
    }
    return node;
  };
  query.variables = projection.map((variable) => {
    const value = 'termType' in variable ? replacement.get(variable.value) : undefined;
    return value ? { expression: value, variable } : substitute(variable);
  }) as SparqlJs.Variable[];
  query.where = substitute(query.where);
  query.order &&= substitute(query.order);
  return new Generator({ prefixes: query.prefixes }).stringify(query);
}

/**
 * The variables linked by owl:sameAs, in classes (a union–find), each with the canonical IRI it is bound to, if any.
 */
class Links {
  private readonly parent = new Map<string, string>();
  private readonly constant = new Map<string, { iri: string; nested: boolean }>();
  /** The variables of the classes, in order of appearance, the objects of owl:sameAs first. */
  private readonly order: string[] = [];

  public link(subject: string, object: string): void {
    this.add(object);
    this.add(subject);
    const [ a, b ] = [ this.find(subject), this.find(object) ];
    if (a !== b) {
      this.parent.set(a, b);
      const bound = this.constant.get(a);
      if (bound) {
        this.bind(b, bound.iri, bound.nested);
      }
    }
  }

  public bind(variable: string, iri: string, nested: boolean): void {
    this.add(variable);
    const root = this.find(variable);
    const bound = this.constant.get(root);
    if (bound && bound.iri !== iri) {
      throw new Error(`?${variable} is the same entity as <${bound.iri}> and <${iri}>`);
    }
    this.constant.set(root, { iri, nested: nested || (bound?.nested ?? false) });
  }

  /**
   * The term replacing each variable of a class: its constant, or else its first projected variable, or else its
   * first variable. A variable keeping its name has no replacement.
   */
  public replacements(projected: string[]): Map<string, SparqlJs.Term> {
    const result = new Map<string, SparqlJs.Term>();
    for (const variable of this.order) {
      const root = this.find(variable);
      const members = this.order.filter(other => this.find(other) === root);
      const bound = this.constant.get(root);
      if (bound) {
        if (bound.nested && members.some(member => projected.includes(member))) {
          throw new Error(`?${variable} is projected, but bound to <${bound.iri}> in a nested pattern only`);
        }
        result.set(variable, DF.namedNode(bound.iri));
      } else {
        const kept = projected.find(name => members.includes(name)) ?? members[0]!;
        if (kept !== variable) {
          result.set(variable, DF.variable(kept));
        }
      }
    }
    return result;
  }

  private add(variable: string): void {
    if (!this.parent.has(variable)) {
      this.parent.set(variable, variable);
      this.order.push(variable);
    }
  }

  private find(variable: string): string {
    let root = variable;
    while (this.parent.get(root) !== root) {
      root = this.parent.get(root)!;
    }
    return root;
  }
}

/** Removes the owl:sameAs patterns, recording the variables they link, and lists the variables in order. */
function removeSameAs(
  patterns: SparqlJs.Pattern[], links: Links, scope: string[], canonical: (iri: string) => string | undefined,
  nested: boolean,
): void {
  const bind = (term: SparqlJs.Term): void => {
    if (term.termType === 'Variable' && !scope.includes(term.value)) {
      scope.push(term.value);
    }
  };
  for (const pattern of patterns) {
    if (pattern.type === 'bgp') {
      pattern.triples = pattern.triples.filter((triple) => {
        const predicate = triple.predicate as SparqlJs.Term;
        bind(triple.subject);
        bind(predicate);
        bind(triple.object);
        if (predicate.termType !== 'NamedNode' || predicate.value !== OWL_SAME_AS) {
          return true;
        }
        if (triple.subject.termType !== 'Variable') {
          // The publisher version has no owl:sameAs triple, so the pattern would match nothing.
          throw new Error(`owl:sameAs from ${triple.subject.value}, which is not a variable`);
        }
        if (triple.object.termType === 'Variable') {
          links.link(triple.subject.value, triple.object.value);
          return false;
        }
        const iri = canonical(triple.object.value);
        if (!iri) {
          throw new Error(`owl:sameAs to ${triple.object.value}, which is not a catalogue entity`);
        }
        links.bind(triple.subject.value, iri, nested);
        return false;
      });
    } else if ('patterns' in pattern) {
      removeSameAs(pattern.patterns, links, scope, canonical, nested || pattern.type !== 'group');
    }
  }
}
