"""
Copyright 2021 Daniel Way
SPDX-License-Identifier: Apache-2.0
"""

import unittest

from regenerator.model import types


class TestFieldMask(unittest.TestCase):
    def test_msb_for_wide_mask_uses_integer_precision(self):
        field = types.Field(name="wide", mask=(1 << 60) - 1, access="RW")
        self.assertEqual(field.msb(), 59)


if __name__ == "__main__":
    unittest.main()
