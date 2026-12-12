# The N-Triples that a FedShop source is served and summarized from, out of its N-Quads (sed -E -f to_nt.sed), as
# local/endpoints.sh makes them:
#   1. the graph, the last term of every line, is dropped (QLever serves one graph per endpoint);
#   2. FedShop writes every xsd:dateTime without its time ("2008-04-11"), which is no valid xsd:dateTime: comparing
#      it is an error, and FILTER drops it (q10 then has no answers). Virtuoso, which computed FedShop's published
#      results, reads it as midnight; the time is added so, and every published answer of batch 0 is then found.
s/[[:space:]]+<[^>[:space:]]*>[[:space:]]*\.[[:space:]]*$/ ./
s/"([0-9]{4}-[0-9]{2}-[0-9]{2})"\^\^<http:\/\/www\.w3\.org\/2001\/XMLSchema#dateTime>/"\1T00:00:00"^^<http:\/\/www.w3.org\/2001\/XMLSchema#dateTime>/g
