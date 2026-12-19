"""
Copyright 2021 Daniel Way
SPDX-License-Identifier: Apache-2.0
"""

import unittest

from regenerator.generator import header


class TestHeaderGenerator(unittest.TestCase):
    def test_header_wraps_peripheral_in_device_namespace(self):
        text = header.fmt_header(
            device_name="Device",
            peripheral_name="PORT",
            peripheral_body="inline namespace PORT {}",
            includes=["<cstdint>", '"default_register.hpp"', '"field.hpp"'],
        )
        self.assertIn('#include "default_register.hpp"', text)
        self.assertIn('#include "field.hpp"', text)
        self.assertIn("namespace Device {", text)
        self.assertIn("inline namespace PORT {}", text)
        self.assertIn("} // namespace Device", text)


if __name__ == "__main__":
    unittest.main()
