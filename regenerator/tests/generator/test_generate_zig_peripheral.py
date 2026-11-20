import os
from pathlib import Path
import subprocess
import tempfile
import unittest

from regenerator.generator import zigstruct
from regenerator.model import members, types


class TestZigPeripheralGenerator(unittest.TestCase):
    def test_register_types_layout_and_grouped_instances(self):
        control = types.Register(
            name="CTRL",
            size=32,
            reset_value=0,
            fields=[
                types.Field(name="Enable", mask=0x1, access="RW"),
                types.Field(
                    name="Mode",
                    mask=0x6,
                    access="RO",
                    value_type=[
                        types.Enumeration(name="Off", value=0),
                        types.Enumeration(name="On", value=1),
                    ],
                ),
            ],
        )
        status = types.Register(name="STATUS", size=8, reset_value=0)
        peripheral = types.Peripheral(
            name="UART",
            structure=types.Struct(
                name="UART_t",
                members=[
                    members.DataMember(type=control, name="CTRL", offset=0),
                    members.DataMember(type=status, name="STATUS", offset=8),
                ],
            ),
            instances={"uart0": 0x4000, "uart1": 0x5000},
        )

        output = zigstruct.generate_peripheral(peripheral)

        self.assertIn("pub const UART = extern struct", output)
        self.assertIn("_reserved_1: [4]u8", output)
        self.assertIn("pub const ModeEnum = enum(u2)", output)
        self.assertIn("regilite.FieldWithAccess(ModeEnum, 0x6, regilite.RO)", output)
        self.assertIn("regilite.Register(u32, 0x0, .{CTRLFields.Enable, CTRLFields.Mode})", output)
        self.assertIn("pub const uart0_base_address: usize = 0x4000", output)
        self.assertIn("pub const uart1_base_address: usize = 0x5000", output)
        self.assertIn("*volatile UART", output)
        self.assertIn("@offsetOf(UART, \"STATUS\") != 8", output)
        self.assertIn("@sizeOf(UART) != 12", output)

    def test_sparse_array_indices_are_flattened_at_their_strided_offsets(self):
        register = types.Register(name="R{}", size=16)
        array = members.MemberArray(
            member=members.DataMember(type=register, name="R{}", offset=0),
            index=["1", "3"],
            increment=4,
        )
        peripheral = types.Peripheral(
            name="Timer",
            structure=types.Struct(name="Timer_t", members=[array]),
            instances={"timer0": 0x1000},
        )

        output = zigstruct.generate_peripheral(peripheral)

        self.assertIn("R1: u16", output)
        self.assertIn("_reserved_1: [2]u8", output)
        self.assertIn("R3: u16", output)
        self.assertIn("@offsetOf(Timer, \"R3\") != 4", output)
        self.assertNotIn("R: [2]u16", output)

    def test_generated_identifiers_are_valid_and_collisions_are_disambiguated(self):
        register = types.Register(
            name="CTRL",
            size=8,
            fields=[
                types.Field(name="A-B", mask=1, access="RW"),
                types.Field(name="A B", mask=2, access="RW"),
            ],
        )
        peripheral = types.Peripheral(
            name="Device-Type",
            structure=types.Struct(
                name="Device-Type_t",
                members=[members.DataMember(type=register, name="CTRL", offset=0)],
            ),
        )

        output = zigstruct.generate_peripheral(peripheral)

        self.assertIn("pub const DeviceType = extern struct", output)
        self.assertIn("pub const A_B = regilite.Field(bool, 0x1)", output)
        self.assertIn("pub const A_B_2 = regilite.Field(bool, 0x2)", output)

    @unittest.skipUnless(os.environ.get("REGILITE_ZIG"), "REGILITE_ZIG is not set")
    def test_generated_module_compiles_with_regilite(self):
        control = types.Register(
            name="CTRL",
            size=32,
            reset_value=0,
            fields=[types.Field(name="Enable", mask=1, access="RW")],
        )
        peripheral = types.Peripheral(
            name="UART",
            structure=types.Struct(
                name="UART_t",
                members=[members.DataMember(type=control, name="CTRL", offset=0)],
            ),
            instances={"uart0": 0x4000},
        )
        generated = zigstruct.generate_peripheral(peripheral)
        generated += (
            '\ntest "generated register and instance declarations compile" {\n'
            "    const pointer: *volatile UART = @ptrFromInt(0x4000);\n"
            "    _ = ctrlRegister(pointer);\n"
            "    _ = uart0();\n"
            "}\n"
        )

        workspace_root = Path(__file__).resolve().parents[3]
        library_path = workspace_root / "regilite-zig" / "src" / "regilite.zig"
        with tempfile.TemporaryDirectory() as temporary_directory:
            source_path = Path(temporary_directory) / "generated.zig"
            source_path.write_text(generated, encoding="ascii")
            result = subprocess.run(
                [
                    os.environ["REGILITE_ZIG"],
                    "test",
                    "--dep",
                    "regilite",
                    f"-Mroot={source_path}",
                    f"-Mregilite={library_path}",
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                universal_newlines=True,
            )

        self.assertEqual(0, result.returncode, result.stdout)

    @unittest.skipUnless(os.environ.get("REGILITE_ZIG"), "REGILITE_ZIG is not set")
    def test_sparse_struct_arrays_and_union_array_views_compile(self):
        register = types.Register(name="R{}", size=16)
        sparse_registers = members.MemberArray(
            member=members.DataMember(type=register, name="R{}", offset=0),
            index=["1", "3"],
            increment=4,
        )
        union_registers = members.MemberArray(
            member=members.DataMember(type=register, name="Window{}", offset=0),
            index=["A", "C"],
            increment=4,
        )
        sparse_union_registers = members.MemberArray(
            member=members.DataMember(type=register, name="Sparse{}", offset=0),
            index=["1", "3"],
            increment=4,
        )
        views = types.Union(
            members=[
                union_registers,
                sparse_union_registers,
                members.DataMember(
                    type=types.Register(name="ALIAS", size=32),
                    name="Alias",
                    offset=0,
                ),
            ]
        )
        peripheral = types.Peripheral(
            name="Timer",
            structure=types.Struct(
                name="Timer_t",
                members=[
                    sparse_registers,
                    members.DataMember(type=views, name="Views", offset=8),
                ],
            ),
        )
        generated = zigstruct.generate_peripheral(peripheral)
        generated += (
            '\ntest "sparse arrays and union views retain their ABI layout" {\n'
            "    if (@offsetOf(Timer, \"R3\") != 4) @compileError(\"sparse offset\");\n"
            "    if (@offsetOf(Timer, \"Views\") != 8) @compileError(\"union offset\");\n"
            "    if (@sizeOf(TimerViews) != 8) @compileError(\"union array size\");\n"
            "}\n"
        )

        workspace_root = Path(__file__).resolve().parents[3]
        library_path = workspace_root / "regilite-zig" / "src" / "regilite.zig"
        with tempfile.TemporaryDirectory() as temporary_directory:
            source_path = Path(temporary_directory) / "generated.zig"
            source_path.write_text(generated, encoding="ascii")
            result = subprocess.run(
                [
                    os.environ["REGILITE_ZIG"],
                    "test",
                    "--dep",
                    "regilite",
                    f"-Mroot={source_path}",
                    f"-Mregilite={library_path}",
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                universal_newlines=True,
            )

        self.assertEqual(0, result.returncode, result.stdout)


if __name__ == "__main__":
    unittest.main()