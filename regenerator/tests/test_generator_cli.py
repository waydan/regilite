import os
import sys
import tempfile
import unittest
from unittest import mock

from regenerator import main
from regenerator.model import types


class TestGeneratorCli(unittest.TestCase):
    def run_main(self, arguments, temporary_directory):
        peripheral = types.Peripheral(
            name="UART",
            instances={"uart0": 0x4000},
        )
        with mock.patch.object(sys, "argv", ["regilite-regenerator", "input.svd"] + arguments):
            with mock.patch.object(main.os, "getcwd", return_value=temporary_directory):
                with mock.patch.object(main, "read_register_definition_file", return_value="<device/>"):
                    with mock.patch.object(main.cmsissvd, "decode_file", return_value=object()):
                        with mock.patch.object(main.cmsissvd, "get_device_name", return_value="Device"):
                            with mock.patch.object(main.cmsissvd, "get_all_peripherals", return_value=[peripheral]):
                                main.main()

    def test_cpp_remains_the_default_output(self):
        with tempfile.TemporaryDirectory() as temporary_directory:
            with mock.patch.object(main.cppstruct, "generate_peripheral", return_value="cpp-body"):
                with mock.patch.object(main.header, "fmt_header", return_value="cpp-output"):
                    self.run_main([], temporary_directory)

            output_path = os.path.join(temporary_directory, "Device", "UART.hpp")
            with open(output_path, "r") as output_file:
                self.assertEqual("cpp-output", output_file.read())
            self.assertFalse(os.path.exists(os.path.join(temporary_directory, "Device", "UART.zig")))

    def test_zig_language_writes_a_zig_module(self):
        with tempfile.TemporaryDirectory() as temporary_directory:
            self.run_main(["--language", "zig"], temporary_directory)

            output_path = os.path.join(temporary_directory, "Device", "UART.zig")
            with open(output_path, "r") as output_file:
                output = output_file.read()
            self.assertIn("pub const uart0_base_address: usize = 0x4000", output)
            self.assertIn("pub fn uart0() *volatile UART", output)
            self.assertFalse(os.path.exists(os.path.join(temporary_directory, "Device", "UART.hpp")))


if __name__ == "__main__":
    unittest.main()