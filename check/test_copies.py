"""Tests of copies.py, with the standard library only: python3 -m unittest discover -s check"""
import io
import json
import os
import tempfile
import unittest
from contextlib import redirect_stdout

import copies

V = 'http://www4.wiwiss.fu-berlin.de/bizer/bsbm/v01/vocabulary/'
LABEL = '<http://www.w3.org/2000/01/rdf-schema#label>'
SAME_AS = '<http://www.w3.org/2002/07/owl#sameAs>'
PRODUCER = f'<{V}producer>'
COUNTRY = f'<{V}country>'


def quads(shop, triples):
    return ''.join(f'{s}\t{p}\t{o}\t<http://www.{shop}.fr/> .\n' for s, p, o in triples)


# vendor0 and ratingsite0 both copy Product5 (the same description), Product6 (a conflicting label), Producer2 (the
# rating site adds a country) and ProductType7 (vendor0 links it to ProductType8).
VENDOR0 = quads('vendor0', [
    ('<http://www.vendor0.fr/Vendor0>', LABEL, '"Shop"'),
    ('<http://www.vendor0.fr/Offer1>', f'<{V}product>', '<http://www.vendor0.fr/Product5>'),
    ('<http://www.vendor0.fr/Product5>', LABEL, '"Phone"'),
    ('<http://www.vendor0.fr/Product5>', PRODUCER, '<http://www.vendor0.fr/Producer2>'),
    ('<http://www.vendor0.fr/Product5>', SAME_AS, f'<{V}Product5>'),
    ('<http://www.vendor0.fr/Product6>', LABEL, '"Tab"'),
    ('<http://www.vendor0.fr/Product6>', PRODUCER, '<http://www.vendor0.fr/Producer3>'),
    ('<http://www.vendor0.fr/ProductType7>', LABEL, '"T"'),
    ('<http://www.vendor0.fr/ProductType7>', SAME_AS, f'<{V}ProductType8>'),
    ('<http://www.vendor0.fr/Producer2>', LABEL, '"Maker"'),
])
RATINGSITE0 = '# a comment line, skipped\n' + quads('ratingsite0', [
    ('<http://www.ratingsite0.fr/Product5>', LABEL, '"Phone"'),
    ('<http://www.ratingsite0.fr/Product5>', PRODUCER, '<http://www.ratingsite0.fr/Producer2>'),
    ('<http://www.ratingsite0.fr/Product5>', SAME_AS, f'<{V}Product5>'),
    ('<http://www.ratingsite0.fr/Product6>', LABEL, '"Tablet"'),
    ('<http://www.ratingsite0.fr/Product6>', PRODUCER, '<http://www.ratingsite0.fr/Producer3>'),
    ('<http://www.ratingsite0.fr/ProductType7>', LABEL, '"T"'),
    ('<http://www.ratingsite0.fr/ProductType7>', SAME_AS, f'<{V}ProductType7>'),
    ('<http://www.ratingsite0.fr/Producer2>', LABEL, '"Maker"'),
    ('<http://www.ratingsite0.fr/Producer2>', COUNTRY, '<http://downlode.org/rdf/iso-3166/countries#FR>'),
])
# Product6 is made by Producer4 in the catalogue, by Producer3 in both copies.
CATALOGUE = '5\t2\n6\t4\n'


class Files(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.mkdtemp()

    def write(self, name, text):
        path = os.path.join(self.folder, name)
        with open(path, 'w', encoding='utf-8') as out:
            out.write(text)
        return path


class TestParse(unittest.TestCase):
    def test_terms_of_a_quad(self):
        self.assertEqual(copies.parse('<http://a>\t<http://p>\t"x \\" y\tz"@en\t<http://g> .\n'),
                         ('<http://a>', '<http://p>', '"x \\" y\tz"@en'))

    def test_triple_without_graph_and_typed_literal(self):
        self.assertEqual(copies.parse('_:b1 <http://p> "1"^^<http://www.w3.org/2001/XMLSchema#int> .'),
                         ('_:b1', '<http://p>', '"1"^^<http://www.w3.org/2001/XMLSchema#int>'))

    def test_blank_and_comment_lines(self):
        self.assertIsNone(copies.parse('   \n'))
        self.assertIsNone(copies.parse('# a comment\n'))

    def test_malformed_line(self):
        with self.assertRaisesRegex(ValueError, 'not an N-Quads line: <http://a> <http://p>'):
            copies.parse('<http://a> <http://p> .')


class TestEntities(unittest.TestCase):
    def test_entity(self):
        self.assertEqual(copies.entity('<http://www.vendor12.fr/ProductFeature40>', copies.COPY), ('ProductFeature', 40))
        self.assertEqual(copies.entity(f'<{V}ProductType7>', copies.CATALOGUE), ('ProductType', 7))
        self.assertIsNone(copies.entity('<http://www.vendor0.fr/Offer1>', copies.COPY))
        self.assertIsNone(copies.entity('"Product5"', copies.COPY))

    def test_key(self):
        self.assertEqual(copies.key('<http://www.ratingsite3.fr/Producer9>'), 'catalogue:Producer9')
        self.assertEqual(copies.key(f'<{V}Product9>'), 'catalogue:Product9')
        self.assertEqual(copies.key('<http://www.vendor0.fr/Vendor0>'), '<http://www.vendor0.fr/Vendor0>')
        self.assertEqual(copies.key('"Phone"'), '"Phone"')


class TestCompare(unittest.TestCase):
    def test_equal(self):
        self.assertIsNone(copies.compare({('p', 'a')}, {('p', 'a')}))

    def test_contained(self):
        self.assertEqual(copies.compare({('p', 'a')}, {('p', 'a'), ('q', 'b')}), 'partial')

    def test_complementary(self):
        self.assertEqual(copies.compare({('p', 'a')}, {('q', 'b')}), 'partial')

    def test_different_values(self):
        self.assertEqual(copies.compare({('p', 'a'), ('q', 'b')}, {('p', 'c')}), 'conflict')


class TestReadSource(Files):
    def test_descriptions_and_links(self):
        descriptions, links = copies.read_source(self.write('vendor0.nq', VENDOR0))
        self.assertEqual(dict(descriptions), {
            ('Product', 5): {(LABEL, '"Phone"'), (PRODUCER, 'catalogue:Producer2')},
            ('Product', 6): {(LABEL, '"Tab"'), (PRODUCER, 'catalogue:Producer3')},
            ('ProductType', 7): {(LABEL, '"T"')},
            ('Producer', 2): {(LABEL, '"Maker"')},
        })
        self.assertEqual(links, [(('Product', 5), f'<{V}Product5>'), (('ProductType', 7), f'<{V}ProductType8>')])


class TestCheck(Files):
    def test_report(self):
        vendor0 = self.write('vendor0.nq', VENDOR0)
        ratingsite0 = self.write('ratingsite0.nq', RATINGSITE0)
        report = copies.check([vendor0, ratingsite0], {5: 2, 6: 4}, 10)
        self.assertEqual(report, {
            'sources': 2, 'entities': 4, 'copies': 8, 'copies_without_link': 4, 'naming_violations': 1,
            'partial_entities': 1, 'conflicting_entities': 1, 'producer_mismatches': 2,
            'examples': {
                'conflicting_entities': [{'entity': 'Product6', 'variants': 2, 'only_in': {
                    vendor0: [[LABEL, '"Tab"']], ratingsite0: [[LABEL, '"Tablet"']]}}],
                'naming_violations': [{'source': vendor0, 'copy': 'ProductType7', 'target': f'<{V}ProductType8>'}],
                'partial_entities': [{'entity': 'Producer2', 'variants': 2, 'only_in': {
                    vendor0: [], ratingsite0: [[COUNTRY, '<http://downlode.org/rdf/iso-3166/countries#FR>']]}}],
                'producer_mismatches': [
                    {'source': vendor0, 'product': 6, 'producers': ['catalogue:Producer3'],
                     'catalogue': ['catalogue:Producer4']},
                    {'source': ratingsite0, 'product': 6, 'producers': ['catalogue:Producer3'],
                     'catalogue': ['catalogue:Producer4']}],
            },
        })

    def test_examples_are_limited(self):
        vendor0 = self.write('vendor0.nq', VENDOR0)
        ratingsite0 = self.write('ratingsite0.nq', RATINGSITE0)
        report = copies.check([vendor0, ratingsite0], {5: 2, 6: 4}, 1)
        self.assertEqual(report['producer_mismatches'], 2)
        self.assertEqual(report['examples']['producer_mismatches'],
                         [{'source': vendor0, 'product': 6, 'producers': ['catalogue:Producer3'],
                           'catalogue': ['catalogue:Producer4']}])

    def test_product_missing_from_the_catalogue(self):
        vendor0 = self.write('vendor0.nq', VENDOR0)
        report = copies.check([vendor0], {6: 3}, 10)
        self.assertEqual(report['producer_mismatches'], 1)
        self.assertEqual(report['examples']['producer_mismatches'],
                         [{'source': vendor0, 'product': 5, 'producers': ['catalogue:Producer2'], 'catalogue': []}])


class TestMain(Files):
    def run_main(self, sources):
        out = os.path.join(self.folder, 'report.json')
        args = ['--catalogue', self.write('catalogue.tsv', CATALOGUE), '--out', out, '--examples', '0', *sources]
        with redirect_stdout(io.StringIO()) as printed:
            status = copies.main(args)
        with open(out, encoding='utf-8') as report:
            return status, json.load(report), json.loads(printed.getvalue())

    def test_violations_exit_1(self):
        status, report, printed = self.run_main([self.write('vendor0.nq', VENDOR0),
                                                 self.write('ratingsite0.nq', RATINGSITE0)])
        self.assertEqual(status, 1)
        self.assertEqual(report['examples'], {'conflicting_entities': [], 'naming_violations': [],
                                              'partial_entities': [], 'producer_mismatches': []})
        self.assertEqual(printed, {'sources': 2, 'entities': 4, 'copies': 8, 'copies_without_link': 4,
                                   'naming_violations': 1, 'partial_entities': 1, 'conflicting_entities': 1,
                                   'producer_mismatches': 2})

    def test_consistent_copies_exit_0(self):
        clean = quads('vendor0', [
            ('<http://www.vendor0.fr/Product5>', PRODUCER, '<http://www.vendor0.fr/Producer2>'),
            ('<http://www.vendor0.fr/Product5>', SAME_AS, f'<{V}Product5>'),
        ])
        status, report, _ = self.run_main([self.write('vendor0.nq', clean), self.write('vendor1.nq', clean.replace(
            'vendor0', 'vendor1'))])
        self.assertEqual(status, 0)
        self.assertEqual({name: value for name, value in report.items() if name != 'examples'},
                         {'sources': 2, 'entities': 1, 'copies': 2, 'copies_without_link': 0, 'naming_violations': 0,
                          'partial_entities': 0, 'conflicting_entities': 0, 'producer_mismatches': 0})


if __name__ == '__main__':
    unittest.main()
