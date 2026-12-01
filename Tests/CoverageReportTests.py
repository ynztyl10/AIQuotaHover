import importlib.util
import tempfile
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location('coverage_report', Path(__file__).resolve().parents[1] / 'Scripts/coverage_report.py')
coverage = importlib.util.module_from_spec(spec)
spec.loader.exec_module(coverage)


class CoverageReportTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / 'Sources').mkdir()
        self.source = self.root / 'Sources/UI.swift'
        self.source.touch()

    def document(self, covered, count=100, name=None):
        return {'data': [{'files': [{'filename': str(name or self.source), 'summary': {'lines': {'covered': covered, 'count': count}}}]}]}

    def test_ui_is_counted_and_missing_sources_fail_closed(self):
        result = coverage.summarize(self.document(95), self.root)
        self.assertEqual(result['percent'], 95)
        self.assertEqual(result['missing'], [])
        (self.root / 'Sources/New.swift').touch()
        result = coverage.summarize(self.document(95), self.root)
        self.assertEqual(len(result['missing']), 1)

    def test_dependencies_do_not_inflate_project_coverage(self):
        document = self.document(1)
        document['data'][0]['files'] += self.document(99999, 99999, self.root / '.build/Dependency.swift')['data'][0]['files']
        self.assertEqual(coverage.summarize(document, self.root)['percent'], 1)

    def test_threshold_does_not_round_up(self):
        self.assertLess(coverage.summarize(self.document(94999, 100000), self.root)['percent'], 95)

    def test_invalid_and_duplicate_counters_rejected(self):
        for covered, total in [(-1, 100), (101, 100)]:
            with self.assertRaises(ValueError):
                coverage.summarize(self.document(covered, total), self.root)
        document = self.document(95)
        document['data'] *= 2
        with self.assertRaises(ValueError):
            coverage.summarize(document, self.root)


if __name__ == '__main__':
    unittest.main()
