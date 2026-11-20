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
        self.assertIn(
            ".Mode = .{ .value_type = CTRLFields.ModeEnum, .offset = 1, .access = regilite.RO }",
            output,
        )
        self.assertIn("pub const Mode = CTRLRegister.Field(.Mode)", output)
        self.assertIn("pub const CTRLIdentity = struct {}", output)
        self.assertIn("regilite.Register(CTRLIdentity, u32, .{", output)
        self.assertIn(".reset = 0x0", output)
        self.assertNotIn("regilite.Field", output)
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
        self.assertIn("pub const A_B = CTRLRegister.Field(.A_B)", output)
        self.assertIn("pub const A_B_2 = CTRLRegister.Field(.A_B_2)", output)
        self.assertIn(".A_B = .{ .value_type = bool, .offset = 0", output)
        self.assertIn(".A_B_2 = .{ .value_type = bool, .offset = 1", output)

    def test_sparse_field_masks_are_rejected_explicitly(self):
        peripheral = types.Peripheral(
            name="Device",
            structure=types.Struct(
                members=[
                    members.DataMember(
                        name="CTRL",
                        offset=0,
                        type=types.Register(
                            name="CTRL",
                            size=8,
                            fields=[types.Field(name="Sparse", mask=0x14, access="RW")],
                        ),
                    )
                ]
            ),
        )

        with self.assertRaisesRegex(
            ValueError, r"Zig field CTRL\.Sparse must occupy contiguous bits \(mask 0x14\)"
        ):
            zigstruct.generate_peripheral(peripheral)

    def test_full_width_enum_rendering_does_not_enumerate_its_value_space(self):
        peripheral = types.Peripheral(
            name="Wide",
            structure=types.Struct(
                members=[
                    members.DataMember(
                        name="VALUE",
                        offset=0,
                        type=types.Register(
                            name="VALUE",
                            size=64,
                            fields=[
                                types.Field(
                                    name="Mode",
                                    mask=(1 << 64) - 1,
                                    access="RW",
                                    value_type=[types.Enumeration(name="Off", value=0)],
                                )
                            ],
                        ),
                    )
                ]
            ),
        )

        output = zigstruct.generate_peripheral(peripheral)

        self.assertIn("enum(u64)", output)
        self.assertIn("        _,", output)
        self.assertIn(".value_type = VALUEFields.ModeEnum, .offset = 0", output)
        if os.environ.get("REGILITE_ZIG"):
            result = self._compile_generated(
                output
                + '\ntest "full-width enum values round trip" {\n'
                + '    const testing = @import("std").testing;\n'
                + "    var storage: u64 = 0;\n"
                + "    var register = VALUERegister.init(&storage);\n"
                + "    const value: VALUEFields.ModeEnum = @fromBackingInt(@as(u64, 0xffff_ffff_ffff_ffff));\n"
                + "    _ = register.write(.{VALUEFields.Mode.init(value)});\n"
                + "    try testing.expectEqual(@as(u64, 0xffff_ffff_ffff_ffff), storage);\n"
                + "    try testing.expectEqual(value, register.extract(VALUEFields.Mode));\n"
                + "}\n"
            )
            self.assertEqual(0, result.returncode, result.stdout)

    @unittest.skipUnless(os.environ.get("REGILITE_ZIG"), "REGILITE_ZIG is not set")
    def test_generated_module_compiles_with_regilite(self):
        control = types.Register(
            name="CTRL",
            size=32,
            reset_value=0,
            fields=[
                types.Field(name="Enable", mask=1, access="RW"),
                types.Field(
                    name="Mode",
                    mask=0x6,
                    access="RW",
                    value_type=[
                        types.Enumeration(name="Off", value=0),
                        types.Enumeration(name="On", value=1),
                    ],
                ),
                types.Field(name="Count", mask=0x38, access="RW"),
            ],
        )
        peripheral = types.Peripheral(
            name="UART",
            structure=types.Struct(
                name="UART_t",
                members=[
                    members.DataMember(type=control, name="CTRL", offset=0),
                    members.DataMember(type=control, name="OTHER", offset=4),
                ],
            ),
            instances={"uart0": 0x4000},
        )
        generated = zigstruct.generate_peripheral(peripheral)
        generated += (
            '\ntest "generated register and instance declarations compile" {\n'
            '    const testing = @import("std").testing;\n'
            "    var peripheral: UART = .{ .CTRL = 0, .OTHER = 0x3f };\n"
            "    var register = ctrlRegister(&peripheral);\n"
            "    try testing.expect(CTRLRegister != OTHERRegister);\n"
            "    try testing.expect(CTRLFields.Enable != OTHERFields.Enable);\n"
            "    try testing.expect(CTRLFields.Mode != OTHERFields.Mode);\n"
            "    try testing.expectEqual(u3, CTRLFields.Count.value_type);\n"
            "    _ = register.write(.{\n"
            "        CTRLFields.Enable.init(true),\n"
            "        CTRLFields.Mode.init(.On),\n"
            "        CTRLFields.Count.init(5),\n"
            "    });\n"
            "    try testing.expectEqual(@as(u32, 0x2b), peripheral.CTRL);\n"
            "    try testing.expectEqual(@as(u32, 0x3f), peripheral.OTHER);\n"
            "    const snapshot = register.captureState();\n"
            "    peripheral.CTRL = 0;\n"
            "    try testing.expectEqual(CTRLFields.ModeEnum.On, snapshot.extract(CTRLFields.Mode));\n"
            "    try testing.expect(snapshot.match(CTRLFields.Enable.init(true)));\n"
            "    try testing.expect(snapshot.matchAll(.{CTRLFields.Count.init(5)}));\n"
            "    try testing.expect(snapshot.matchAny(.{CTRLFields.Mode.init(.Off), CTRLFields.Mode.init(.On)}));\n"
            "    _ = uart0();\n"
            "}\n"
        )

        result = self._compile_generated(generated)
        self.assertEqual(0, result.returncode, result.stdout)

    @unittest.skipUnless(os.environ.get("REGILITE_ZIG"), "REGILITE_ZIG is not set")
    def test_register_with_64_boolean_fields_compiles_and_writes(self):
        register = types.Register(
            name="BITS",
            size=64,
            fields=[
                types.Field(name=f"Bit{index}", mask=1 << index, access="RW")
                for index in range(64)
            ],
        )
        peripheral = types.Peripheral(
            name="Device",
            structure=types.Struct(
                members=[members.DataMember(type=register, name="BITS", offset=0)]
            ),
        )
        values = ", ".join(f"BITSFields.Bit{index}.init(true)" for index in range(64))
        generated = (
            zigstruct.generate_peripheral(peripheral)
            + '\ntest "all register fields are supported" {\n'
            + '    const testing = @import("std").testing;\n'
            + "    var storage: u64 = 0;\n"
            + "    var register = BITSRegister.init(&storage);\n"
            + f"    _ = register.write(.{{{values}}});\n"
            + "    try testing.expectEqual(@as(u64, 0xffff_ffff_ffff_ffff), storage);\n"
            + f"    try testing.expect(register.captureState().matchAll(.{{{values}}}));\n"
            + "}\n"
        )

        result = self._compile_generated(generated)
        self.assertEqual(0, result.returncode, result.stdout)

    @unittest.skipUnless(os.environ.get("REGILITE_ZIG"), "REGILITE_ZIG is not set")
    def test_generated_identical_registers_reject_each_others_fields(self):
        register = types.Register(
            name="CTRL",
            size=8,
            fields=[types.Field(name="Enable", mask=1, access="RW")],
        )
        peripheral = types.Peripheral(
            name="Device",
            structure=types.Struct(
                members=[
                    members.DataMember(type=register, name="FIRST", offset=0),
                    members.DataMember(type=register, name="SECOND", offset=1),
                ]
            ),
        )
        generated = zigstruct.generate_peripheral(peripheral)
        exercise = (
            '\ntest "register field membership" {\n'
            "    var peripheral: Device = .{ .FIRST = 0, .SECOND = 0 };\n"
            "    var first = firstRegister(&peripheral);\n"
            "    _ = first.write(.{FIRSTFields.Enable.init(true)});\n"
            "}\n"
        )

        positive = self._compile_generated(generated + exercise)
        self.assertEqual(0, positive.returncode, positive.stdout)
        negative = self._compile_generated(
            generated + exercise.replace("FIRSTFields.Enable", "SECONDFields.Enable")
        )
        self.assertNotEqual(0, negative.returncode, negative.stdout)
        self.assertIn("field is not a member of this register", negative.stdout)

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

        result = self._compile_generated(generated)
        self.assertEqual(0, result.returncode, result.stdout)

    def _compile_generated(self, generated):
        workspace_root = Path(__file__).resolve().parents[3]
        library_path = workspace_root / "regilite-zig" / "src" / "regilite.zig"
        with tempfile.TemporaryDirectory() as temporary_directory:
            source_path = Path(temporary_directory) / "generated.zig"
            source_path.write_text(generated, encoding="ascii")
            return subprocess.run(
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


if __name__ == "__main__":
    unittest.main()