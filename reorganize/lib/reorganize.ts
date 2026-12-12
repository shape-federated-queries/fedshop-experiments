import { mkdirSync, writeFileSync } from 'node:fs';
import { basename, join } from 'node:path';
import { Fragmenter, QuadSinkFile, QuadSourceFile } from 'rdf-dataset-fragmenter';
import { SourceIndex } from './source-index.ts';
import { GraphStrategy, PublisherTransformer, SpecializeTransformer } from './transformers.ts';

export const VERSIONS = [ 'specialized', 'publisher' ] as const;
export type Version = typeof VERSIONS[number];

export interface ReorganizeOptions {
  version: Version;
  /** An original source, `<shop>.nq`. */
  source: string;
  groups: number;
  /** The folder of the output: one `<target source>.nq` per source the original one contributes to. */
  out: string;
}

/**
 * Reorganizes one original source into the sources of a derived version, in two passes over the file: the first
 * indexes it, the second streams it through rdf-dataset-fragmenter with the transformer of the version, routing
 * every quad to the file of its graph. Also writes `products.tsv`, the producer of every product of the source, and
 * `items.tsv`, the group of every offer and review.
 * The quads of a file are in the order of the original source; assembling a batch sorts and deduplicates them.
 */
export async function reorganizeSource(options: ReorganizeOptions): Promise<void> {
  const shop = basename(options.source, '.nq');
  const source = new QuadSourceFile({ filePath: options.source });
  const index = await SourceIndex.read(shop, options.groups, source.getQuads());
  mkdirSync(options.out, { recursive: true });
  await new Fragmenter({
    quadSource: source,
    transformers: [ options.version === 'specialized' ? new SpecializeTransformer(index) : new PublisherTransformer(index) ],
    fragmentationStrategy: new GraphStrategy(),
    quadSink: new QuadSinkFile({
      outputFormat: 'application/n-quads',
      fileExtension: '.nq',
      iriToPath: {
        // A shard, `http://www.vendor0.fr/g1/` or `http://www.producers.fr/g1/`, and any other source.
        '^http://www\\.([a-z]+[0-9]*)\\.fr/g([0-9]+)/$': join(options.out, '$1-g$2'),
        '^http://www\\.([a-z]+[0-9]*)\\.fr/$': join(options.out, '$1'),
      },
    }),
  }).fragment();
  const tsv = (rows: (string | number)[][]): string => rows.map(row => `${row.join('\t')}\n`).join('');
  writeFileSync(join(options.out, 'products.tsv'), tsv(index.products()));
  writeFileSync(join(options.out, 'items.tsv'), tsv(index.items()));
}
