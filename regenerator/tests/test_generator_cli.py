import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

from regenerator import main
from regenerator.model import types


class TestGeneratorCli(unittest.TestCase):
    def test_package_module_entry_point_generates_both_languages(self):
        package_root = Path(__file__).resolve().parents[1]
        environment = os.environ.copy()
        environment["PYTHONPATH"] = str(package_root)
        definition = """<device>
            <name>Device</name>
            <peripherals>
                <peripheral>
                    <name>UART</name>
                    <baseAddress>0x4000</baseAddress>
                </peripheral>
            </peripherals>
        </device>"""
        with tempfile.TemporaryDirectory() as temporary_directory:
            input_path = Path(temporary_directory) / "input.svd"
            input_path.write_text(definition, encoding="ascii")
            for arguments, extension in (([], "hpp"), (["--language", "zig"], "zig")):
                with self.subTest(extension=extension):
                    result = subprocess.run(
                        [sys.executable, "-m", "regenerator", str(input_path)] + arguments,
                        cwd=temporary_directory,
                        env=environment,
                        stdout=subprocess.PIPE,
                        stderr=subprocess.STDOUT,
                        universal_newlines=True,
                    )
                    self.assertEqual(0, result.returncode, result.stdout)
                    output_path = Path(temporary_directory) / "Device" / f"UART.{extension}"
                    self.assertTrue(output_path.is_file(), result.stdout)
                    self.assertTrue(output_path.read_text())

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
            with open(output_path, "rb") as output_file:
                self.assertNotIn(b"\r\n", output_file.read())
            self.assertFalse(os.path.exists(os.path.join(temporary_directory, "Device", "UART.hpp")))


if __name__ == "__main__":
    unittest.main()