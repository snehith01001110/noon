#!/usr/bin/env python3
"""Offline dependency policy checks with invented package and advisory metadata."""
from datetime import date
import unittest
from unittest.mock import patch

from check_advisories import affects, exceptions, upstream
from check_dependencies import violations


class DependencyChecks(unittest.TestCase):
    def test_inventory_refuses_unreviewed_changes(self):
        reviewed = {'licenses': ['MIT'], 'sources': ['registry'], 'limits': {'runtime': 1},
                    'direct': {'Runtime': {'crate': 'Purpose'}}}
        counts = {'counts': {'runtime': 1}, 'licenses': ['MIT'], 'sources': ['registry']}
        direct = {'Runtime': {'crate'}}
        self.assertEqual(list(violations(reviewed, counts, direct)), [])
        breaking = {'counts': {'runtime': 2}, 'licenses': ['Unknown'], 'sources': ['other']}
        self.assertEqual(len(list(violations(reviewed, breaking, {'Runtime': {'new-crate'}}))), 5)

    def test_advisory_ranges_and_unknown_ranges(self):
        self.assertTrue(affects('1.2.3', '>= 1.0.0, <= 1.2.3'))
        self.assertFalse(affects('1.2.4', '>= 1.0.0, <= 1.2.3'))
        self.assertTrue(affects('2.0.1', '1.3.1, 2.0.1'))
        self.assertIsNone(affects('1.2.3', 'before a commit'))

    def test_repository_advisories_only_recognize_unconditional_exact_fixes(self):
        def report(identifier, patched):
            return {'state': 'published', 'ghsa_id': identifier, 'html_url': 'https://example.test/advisory',
                    'vulnerabilities': [{'package': {'name': 'sample'}, 'vulnerable_version_range': 'All',
                                         'patched_versions': patched}]}

        advisories = [report('single', '1.2.3'), report('list', '1.3.0, v1.2.3'),
                      report('earlier', '1.2.2'), report('partial', '1.2'),
                      report('conditional', '1.2.3 (with mitigation)'), report('all', '*'),
                      report('leading-zero', '1.02.3'), report('unicode', '\uff11.\uff12.\uff13'),
                      report('mixed', '1.2.3, 1.03.0')]
        with (patch('check_advisories.ADVISORY_ROOTS', {'example/sample': {'sample'}, 'n0-computer/iroh': set()}),
              patch('check_advisories.upstream_versions', return_value={'sample': {'1.2.3', '1.2.3-rc.1'}}),
              patch('check_advisories.repository_advisories', return_value=advisories)):
            findings = list(upstream([], None))
            self.assertEqual([identifier for identifier, _, version, _ in findings if version == '1.2.3'],
                             ['earlier', 'partial', 'conditional', 'all', 'leading-zero', 'unicode', 'mixed'])
            self.assertEqual([identifier for identifier, _, version, _ in findings if version == '1.2.3-rc.1'],
                             [item['ghsa_id'] for item in advisories])

    def test_exceptions_require_an_exact_version_reason_and_expiry(self):
        item = {'id': 'ADVISORY-TEST', 'name': 'sample', 'version': '1.2.3',
                'reason': 'Fixture only', 'expires': '2026-12-25'}
        self.assertEqual(exceptions([item], date(2026, 12, 25)), {('ADVISORY-TEST', 'sample', '1.2.3')})
        with self.assertRaises(ValueError):
            exceptions([item], date(2026, 12, 26))
        with self.assertRaises(ValueError):
            exceptions([{**item, 'reason': ' '}], date(2026, 12, 25))


if __name__ == '__main__':
    unittest.main()
