# The three versions of FedShop

FedShop (Dang et al., ISWC 2023) federates an e-commerce dataset generated from the BSBM model: products described
by producers, offers by vendors, reviews by rating sites. This repository prepares it in three versions. They
contain the same data and differ only in how it is divided into sources. Each version adds one change to the
previous one, so a difference in source selection between two versions comes from that change alone.

| Version | Sources | Change |
|---------|---------|--------|
| `original` | `vendor{V}`, `ratingsite{R}` | none: FedShop200 as published |
| `specialized` | `vendor{V}-g{g}`, `ratingsite{R}-g{g}` | each shop is split by the producers of the products it covers |
| `publisher` | `producers-g{g}`, `catalog`, `vendor{V}`, `vendor{V}-g{g}`, `ratingsite{R}`, `ratingsite{R}-g{g}` | each entity is described once, by the source that publishes it |

## The original model

FedShop200 (Zenodo record 7919872) has 100 vendors and 100 rating sites. Each is one N-Quads file whose quads all
sit in one graph, `<http://www.vendor{V}.fr/>` or `<http://www.ratingsite{R}.fr/>`. Batch k of the benchmark is the
federation of `vendor0` to `vendor{10k+9}` and `ratingsite0` to `ratingsite{10k+9}`, so a batch only adds sources to
the previous one.

- A **vendor** describes itself (`bsbm:Vendor`) and its offers (`bsbm:Offer`, with `bsbm:product`, `bsbm:vendor`,
  price, validity, delivery days).
- A **rating site** describes itself (`bsbm:RatingSite`), its reviewers (`bsbm:Person`) and their reviews
  (`bsbm:Review`, with `bsbm:reviewFor`, `rev:reviewer`, title, text, ratings).
- Both also describe **every catalogue entity they refer to**: the product, its product types, its product
  features and its producer. Each source has its own copy, named in its own authority
  (`http://www.vendor0.fr/Product10600`), with an `owl:sameAs` link to the catalogue IRI
  (`http://www4.wiwiss.fu-berlin.de/bizer/bsbm/v01/vocabulary/Product10600`). The catalogue itself is in no
  source. The copies of one entity carry the same description in every source.
- The queries join sources through these links, `?localProduct owl:sameAs bsbm:Product10600`.

**Why the shapes of FedShop are not selective.** Every vendor uses the same classes and predicates, and so does
every rating site. Every source names its entities in its own authority, including its copies of shared
products. A shape of a vendor therefore describes every vendor equally, up to the authority, and a shape-based
source selection can only separate vendors from rating sites.

## Producer groups

Every product has exactly one producer, so the products are divided by producer. For a number of groups K
(`producer_groups` in `group_vars/all.yml`, 4 by default), producer P is in group `P mod K`. The group of a producer
depends only on its number, so it is the same in every batch.

## The `specialized` version

Each shop is split into one source per producer group, as if every shop specialized in the products of some
producers.

- The offers of vendor V on products of group g go to source `vendor{V}-g{g}`, with the copies of these products,
  of their types, features and producers. Rating site R is split the same way by the product each review is for:
  `ratingsite{R}-g{g}` holds the reviews of group g, their copies, and their reviewers.
- These entities get the path segment `g{g}/` after the authority: `http://www.vendor{V}.fr/g{g}/Offer{M}`,
  `http://www.vendor{V}.fr/g{g}/Product{M}`, `http://www.ratingsite{R}.fr/g{g}/Review{M}`.
- The vendor's own description (`http://www.vendor{V}.fr/Vendor{V}`) and the rating site's are written in every
  shard of the shop, unchanged. So is a reviewer, in every shard holding one of their reviews.
- The graph of each source is its own name, `<http://www.vendor{V}.fr/g{g}/>`.
- `owl:sameAs` links, classes and countries are unchanged, and so are the queries.

**Invariant.** Removing the segment `g{g}/` from every IRI maps the union of the specialized sources onto the
union of the original sources exactly, as sets of triples. The answers of every query are the original answers
under the same mapping.

## The `publisher` version

Each entity is described once, by the source of its publisher, and named in that publisher's authority.

1. **Canonical IRIs.**
   - The products and the producer of producer P are named in its authority: `http://www.producer{P}.fr/Product{M}`
     and `http://www.producer{P}.fr/Producer{P}`.
   - The product types and features are named in the authority of the catalogue:
     `http://www.catalog.fr/ProductType{M}`, `http://www.catalog.fr/ProductFeature{M}`.
   - Offers, vendors, reviews, reviewers and rating sites keep their names in the specialized version.
   - Every copy of a catalogue entity, and its catalogue IRI, is replaced by the canonical IRI. The `owl:sameAs`
     links are dropped, since they now link an entity to itself.
2. **Sources.**
   - `producers-g{g}` hosts the producers of group g and their products, each still named in its own authority.
     FedShop200 has 3,899 producers: one source per producer would make a federation of thousands of sources,
     so the producers are hosted by group, aligned with the shards of the shops.
   - `catalog` holds the product types and features.
   - `vendor{V}` holds the vendor's description, and `ratingsite{R}` the rating site's and its reviewers.
   - `vendor{V}-g{g}` holds the offers of group g, and `ratingsite{R}-g{g}` the reviews of group g. They refer to
     the products by their canonical IRIs and hold no copy.
3. **Queries.** Each pattern `?local owl:sameAs <c>` is removed, `?local` is replaced by the canonical IRI of
   `<c>`, and the other constants are mapped to their canonical IRIs. Nothing else changes.

**Invariant.** Mapping every copy and catalogue IRI of the original union to its canonical IRI, mapping offers and
reviews as in the specialized version, and dropping the `owl:sameAs` triples gives the union of the publisher
sources exactly, as sets of triples. This holds because the copies of an entity carry the same description in
every source, which the check verifies. The answers of every query are the original answers under the mapping.

**Effect on the shapes.** Each kind of source has its own classes and predicates, and every entity is named once.
An offer shape of `vendor{V}-g{g}` refers to products in the authorities of the producers of group g only, so a
query about a product of another group does not need that source. Joins between sources are joins on one IRI
instead of chains of `owl:sameAs`.
