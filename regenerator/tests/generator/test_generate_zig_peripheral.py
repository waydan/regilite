import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

from regenerator.generator import zigstruct
from regenerator.model import members, types


class TestZigPeripheralGenerator(unittest.TestCase):
    def test_meta_type_names_preserve_register_and_field_spelling(self):
        register = types.Register(
            name="ABCD_X",
            size=8,
            fields=[
                types.Field(
                    name="MODE_SEL",
                    mask=3,
                    access="RW",
                    value_type=[types.Enumeration(name="On", value=1)],
                )
            ],
        )
        peripheral = types.Peripheral(
            name="Device",
            structure=types.Struct(
                members=[members.DataMember(type=register, name="ABCD_X", offset=0)]
            ),
        )
        output = zigstruct.generate_peripheral(peripheral)
        self.assertIn("pub const ABCD_X_f = struct {", output)
        self.assertIn("pub const ABCD_X_l = packed struct(u8) {", output)
        self.assertIn("pub const ABCD_X_r = regilite.Register(ABCD_X_l,", output)
        self.assertIn("pub const MODE_SEL_e = enum(u2) {", output)
        self.assertIn("MODE_SEL: ABCD_X_f.MODE_SEL_e,", output)
        if os.environ.get("REGILITE_ZIG"):
            result = self._compile_generated(
                output
                + "\ncomptime { _ = @typeInfo(ABCD_X_r); _ = @typeInfo(ABCD_X_l); }\n"
            )
            self.assertEqual(0, result.returncode, result.stdout)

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
        self.assertIn("pub const Mode_e = enum(u2)", output)
        self.assertIn("pub const CTRL_l = packed struct(u32)", output)
        self.assertIn("Mode: CTRL_f.Mode_e", output)
        self.assertIn(".Mode = regilite.RO", output)
        self.assertIn("._reserved_0 = regilite.Reserved", output)
        self.assertNotIn("CTRL_r.Field", output)
        self.assertNotIn("Identity", output)
        self.assertIn("regilite.Register(CTRL_l, .{", output)
        self.assertIn(".reset = 0x0", output)
        self.assertNotIn("regilite.Field", output)
        self.assertIn("pub const uart0_base_address: usize = 0x4000", output)
        self.assertIn("pub const uart1_base_address: usize = 0x5000", output)
        self.assertIn("*volatile UART", output)
        self.assertIn("@offsetOf(UART, \"STATUS\") != 8", output)
        self.assertIn("@sizeOf(UART) != 12", output)
        self.assertIn("pub const STATUS_l = packed struct(u8)", output)
        self.assertIn("    _reserved_0: u8,", output)
        self.assertIn("pub const STATUS_f = struct {};", output)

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
        self.assertIn("    A_B: bool,", output)
        self.assertIn("    A_B_2: bool,", output)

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

    def test_overlapping_and_out_of_range_fields_are_rejected_before_rendering(self):
        overlapping = types.Register(
            name="CTRL",
            size=8,
            fields=[
                types.Field(name="First", mask=0x3, access="RW"),
                types.Field(name="Second", mask=0x6, access="RW"),
            ],
        )
        out_of_range = types.Register(
            name="CTRL",
            size=8,
            fields=[types.Field(name="Outside", mask=0x100, access="RW")],
        )

        for register, message in (
            (overlapping, "overlapping Zig fields in CTRL.Second"),
            (out_of_range, "Zig field CTRL.Outside extends beyond register storage"),
        ):
            peripheral = types.Peripheral(
                name="Device",
                structure=types.Struct(
                    members=[members.DataMember(type=register, name="CTRL", offset=0)]
                ),
            )
            with self.subTest(message=message):
                with self.assertRaisesRegex(ValueError, message):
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
        self.assertIn("Mode: VALUE_f.Mode_e", output)
        if os.environ.get("REGILITE_ZIG"):
            result = self._compile_generated(
                output
                + '\ntest "full-width enum values round trip" {\n'
                + '    const testing = @import("std").testing;\n'
                + "    var storage: u64 = 0;\n"
                + "    var register = VALUE_r.init(&storage);\n"
                + "    const value: VALUE_f.Mode_e = @enumFromInt(@as(u64, 0xffff_ffff_ffff_ffff));\n"
                + "    _ = register.write(.{ .Mode = value });\n"
                + "    try testing.expectEqual(@as(u64, 0xffff_ffff_ffff_ffff), storage);\n"
                + "    try testing.expectEqual(value, register.extract(.Mode));\n"
                + "}\n"
            )
            self.assertEqual(0, result.returncode, result.stdout)

    @unittest.skipUnless(os.environ.get("REGILITE_ZIG"), "REGILITE_ZIG is not set")
    def test_duplicate_enum_values_keep_named_aliases(self):
        register = types.Register(
            name="STATUS",
            size=8,
            fields=[
                types.Field(
                    name="Mode",
                    mask=0x3,
                    access="RW",
                    value_type=[
                        types.Enumeration(name="Idle", value=0),
                        types.Enumeration(name="Active", value=1),
                        types.Enumeration(name="Busy", value=1),
                    ],
                )
            ],
        )
        peripheral = types.Peripheral(
            name="Device",
            structure=types.Struct(
                members=[members.DataMember(type=register, name="STATUS", offset=0)]
            ),
        )
        generated = zigstruct.generate_peripheral(peripheral)
        self.assertIn("pub const Mode_e_Busy: Mode_e = Mode_e.Active;", generated)
        generated += (
            '\ntest "duplicate enum tags retain the same raw value" {\n'
            "    var storage: u8 = 0;\n"
            "    var register = STATUS_r.init(&storage);\n"
            "    _ = register.write(.{ .Mode = STATUS_f.Mode_e_Busy });\n"
            "    try @import(\"std\").testing.expectEqual(@as(u8, 1), storage);\n"
            "}\n"
        )
        result = self._compile_generated(generated)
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
            "    try testing.expect(CTRL_r == OTHER_r);\n"
            "    try testing.expect(CTRL_f.Mode_e == OTHER_f.Mode_e);\n"
            "    try testing.expectEqual(u3, @TypeOf(@as(CTRL_l, undefined).Count));\n"
            "    _ = register.write(.{ .Enable = true, .Mode = .On, .Count = 5 });\n"
            "    try testing.expectEqual(@as(u32, 0x2b), peripheral.CTRL);\n"
            "    try testing.expectEqual(@as(u32, 0x3f), peripheral.OTHER);\n"
            "    const snapshot = register.captureState();\n"
            "    peripheral.CTRL = 0;\n"
            "    try testing.expectEqual(CTRL_f.Mode_e.On, snapshot.extract(.Mode));\n"
            "    try testing.expect(snapshot.matchAll(.{ .Enable = true }));\n"
            "    try testing.expect(snapshot.matchAll(.{ .Count = 5 }));\n"
            "    try testing.expect(snapshot.matchAny(.{ .Mode = .On, .Enable = false }));\n"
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
        values = ", ".join(f".Bit{index} = true" for index in range(64))
        generated = (
            zigstruct.generate_peripheral(peripheral)
            + '\ntest "all register fields are supported" {\n'
            + '    const testing = @import("std").testing;\n'
            + "    var storage: u64 = 0;\n"
            + "    var register = BITS_r.init(&storage);\n"
            + f"    _ = register.write(.{{{values}}});\n"
            + "    try testing.expectEqual(@as(u64, 0xffff_ffff_ffff_ffff), storage);\n"
            + f"    try testing.expect(register.captureState().matchAll(.{{{values}}}));\n"
            + "}\n"
        )

        result = self._compile_generated(generated)
        self.assertEqual(0, result.returncode, result.stdout)

    def test_schema_sharing_uses_fields_enums_policies_and_reset(self):
        def make_register(mask=3, access="RW", reset=0, enum_value=1):
            return types.Register(
                name="CTRL",
                size=8,
                reset_value=reset,
                fields=[
                    types.Field(
                        name="Mode",
                        mask=mask,
                        access=access,
                        value_type=[
                            types.Enumeration(name="Off", value=0),
                            types.Enumeration(name="On", value=enum_value),
                        ],
                    )
                ],
            )

        variants = [
            ("FIRST", make_register()),
            ("SECOND", make_register()),
            ("BITS", make_register(mask=0xC)),
            ("POLICY", make_register(access="RO")),
            ("RESET", make_register(reset=1)),
            ("ENUM", make_register(enum_value=2)),
        ]
        variants[1][1].fields[0].description = "Second hardware instance"
        variants[1][1].fields[0].value_type.reverse()
        peripheral = types.Peripheral(
            name="Device",
            structure=types.Struct(
                members=[
                    members.DataMember(type=register, name=name, offset=index)
                    for index, (name, register) in enumerate(variants)
                ]
            ),
        )
        generated = zigstruct.generate_peripheral(peripheral)
        for suffix in ("_f", "_l", "_r"):
            self.assertIn(f"pub const SECOND{suffix} = FIRST{suffix};", generated)
            for name in ("BITS", "POLICY", "RESET", "ENUM"):
                self.assertNotIn(f"pub const {name}{suffix} = FIRST{suffix};", generated)
        self.assertIn("// Mode: Second hardware instance", generated)
        if os.environ.get("REGILITE_ZIG"):
            exercise = '''
fn configure(register: FIRST_r, mode: FIRST_f.Mode_e) void {
    var handle = register;
    _ = handle.write(.{ .Mode = mode });
}
fn inspect(snapshot: FIRST_r.Snapshot) FIRST_f.Mode_e {
    return snapshot.extract(.Mode);
}
test "independent equivalent schemas share typed functions and state" {
    const testing = @import("std").testing;
    var device: Device = .{ .FIRST = 0, .SECOND = 0, .BITS = 0, .POLICY = 0, .RESET = 0, .ENUM = 0 };
    var first = firstRegister(&device);
    var second: FIRST_r = secondRegister(&device);
    configure(second, SECOND_f.Mode_e.On);
    try testing.expectEqual(@as(u8, 0), device.FIRST);
    try testing.expectEqual(@as(u8, 1), device.SECOND);
    try testing.expectEqual(FIRST_f.Mode_e.On, inspect(second.captureState()));
    configure(first, FIRST_f.Mode_e.On);
    try testing.expectEqual(FIRST_f.Mode_e.On, inspect(first.captureState()));
    try testing.expect(FIRST_l == SECOND_l);
    try testing.expect(FIRST_r == SECOND_r);
    try testing.expect(FIRST_r.Snapshot == SECOND_r.Snapshot);
    inline for (.{ BITS_r, POLICY_r, RESET_r, ENUM_r }) |Other| {
        try testing.expect(FIRST_r != Other);
        try testing.expect(FIRST_r.Snapshot != Other.Snapshot);
    }
}
'''
            result = self._compile_generated(generated + exercise)
            self.assertEqual(0, result.returncode, result.stdout)

    @unittest.skipUnless(os.environ.get("REGILITE_ZIG"), "REGILITE_ZIG is not set")
    def test_generated_identical_registers_accept_structural_updates(self):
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
            '\ntest "equivalent registers share snapshot types" {\n'
            "    var peripheral: Device = .{ .FIRST = 0, .SECOND = 0 };\n"
            "    var first = firstRegister(&peripheral);\n"
            "    var second = secondRegister(&peripheral);\n"
            "    const update = .{ .Enable = true };\n"
            "    _ = first.write(update);\n"
            "    _ = second.write(update);\n"
            "    const saved: FIRST_r.Snapshot = second.captureState();\n"
            "    try @import(\"std\").testing.expect(saved.matchAll(.{ .Enable = true }));\n"
            "    try @import(\"std\").testing.expect(FIRST_r == SECOND_r);\n"
            "}\n"
        )

        result = self._compile_generated(generated + exercise)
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

        result = self._compile_generated(generated)
        self.assertEqual(0, result.returncode, result.stdout)

    @unittest.skipUnless(os.environ.get("REGILITE_ZIG"), "REGILITE_ZIG is not set")
    def test_optimized_register_access_counts_match_mask_references(self):
        source = """
const regilite = @import("regilite");
const Overwrite_l = packed struct(u32) { value: u32 };
const Overwrite = regilite.Register(Overwrite_l, .{});
const Rmw_l = packed struct(u8) { value: bool, neighbor: u7 };
const Rmw = regilite.Register(Rmw_l, .{});
const Part_l = packed struct(u32) { prefix: u8, value: u8, rest: u16 };
const Part = regilite.PartitionRegister(Part_l, .{});

export fn overwrite(pointer: *volatile u32, value: u32) void {
    var register = Overwrite.init(pointer);
    _ = register.write(.{ .value = value });
}
export fn referenceOverwrite(pointer: *volatile u32, value: u32) void {
    pointer.* = value;
}
export fn readModifyWrite(pointer: *volatile u8, value: bool) void {
    var register = Rmw.init(pointer);
    _ = register.write(.{ .value = value });
}
export fn referenceReadModifyWrite(pointer: *volatile u8, value: bool) void {
    const previous = pointer.*;
    pointer.* = (previous & 0xfe) | @as(u8, @intFromBool(value));
}
export fn partitionWrite(pointer: *volatile u32, value: u8) void {
    var register = Part.init(pointer);
    _ = register.write(.{ .value = value });
}
export fn referencePartitionWrite(pointer: *volatile u32, value: u8) void {
    const byte_pointer: *volatile u8 = @ptrFromInt(@intFromPtr(pointer) + 1);
    const previous = byte_pointer.*;
    byte_pointer.* = (previous & 0) | value;
}
export fn liveMatch(pointer: *volatile u8, expected: bool) bool {
    const register = Rmw.init(pointer);
    return register.matchAll(.{ .value = expected });
}
export fn referenceLiveMatch(pointer: *volatile u8, expected: bool) bool {
    return (pointer.* & 1) == @intFromBool(expected);
}
"""
        workspace_root = Path(__file__).resolve().parents[3]
        library_path = workspace_root / "regilite-zig" / "src" / "regilite.zig"
        with tempfile.TemporaryDirectory() as temporary_directory:
            source_path = Path(temporary_directory) / "codegen.zig"
            assembly_path = Path(temporary_directory) / "codegen.s"
            source_path.write_text(source, encoding="ascii")
            result = subprocess.run(
                [
                    os.environ["REGILITE_ZIG"],
                    "build-obj",
                    "-OReleaseFast",
                    "-target",
                    "x86_64-windows-gnu",
                    "--dep",
                    "regilite",
                    f"-Mroot={source_path}",
                    f"-Mregilite={library_path}",
                    f"-femit-asm={assembly_path}",
                    "-fno-emit-bin",
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                universal_newlines=True,
            )
            self.assertEqual(0, result.returncode, result.stdout)
            assembly = assembly_path.read_text(encoding="ascii")

        def memory_accesses(function_name):
            label = f"codegen.{function_name}:"
            if label not in assembly:
                alias = re.search(
                    rf"^{re.escape(function_name)} = [\w.]+\.([A-Za-z_]\w*)$",
                    assembly,
                    re.MULTILINE,
                )
                self.assertIsNotNone(alias, function_name)
                return memory_accesses(alias.group(1))
            start = assembly.index(label)
            end = re.search(r"^\.Lfunc_end\d+:", assembly[start:], re.MULTILINE)
            self.assertIsNotNone(end, function_name)
            body = assembly[start : start + end.start()]
            accesses = []
            for line in body.splitlines():
                if "[" not in line:
                    continue
                instruction = line.strip()
                operands = instruction.split(None, 1)[1].split(",", 1)
                direction = "store" if "[" in operands[0] else "load"
                width = next(
                    (name for name in ("byte", "word", "dword", "qword") if f"{name} ptr" in instruction),
                    None,
                )
                self.assertIsNotNone(width, instruction)
                accesses.append((direction, width))
            return accesses

        expectations = {
            "overwrite": {"store": 1},
            "readModifyWrite": {"load": 1, "store": 1},
            "partitionWrite": {"load": 1, "store": 1},
            "liveMatch": {"load": 1},
        }
        for operation, expected_counts in expectations.items():
            with self.subTest(operation=operation):
                actual = memory_accesses(operation)
                reference = memory_accesses(f"reference{operation[0].upper()}{operation[1:]}")
                counts = {kind: sum(direction == kind for direction, _ in actual) for kind in ("load", "store")}
                counts = {kind: count for kind, count in counts.items() if count}
                self.assertEqual(expected_counts, counts)
                self.assertEqual(sorted(actual), sorted(reference))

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