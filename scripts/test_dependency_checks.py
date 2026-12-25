#!/usr/bin/env python3
"""Offline dependency policy checks with invented package and advisory metadata."""
from datetime import date
import unittest

from check_advisories import affects, exceptions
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
