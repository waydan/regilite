const std = @import("std");

const Operation = enum {
    write,
    mixed_write,
    extract,
    match,
    match_all,
    match_any,
    snapshot_extract,
    snapshot_match,
    snapshot_match_all,
    snapshot_match_any,
    snapshot_assignment,
    register_assignment,
    field_assignment,
};

const Invalid = enum {
    negative_offset,
    noninteger_offset,
    outside_storage,
    too_wide,
    zero_width,
    invalid_value,
    comptime_value,
    not_a_type,
    signed_enum,
    obsolete_mask,
    missing_offset,
    missing_type,
    overlap,
    unnamed_fields,
    invalid_fields,
    invalid_descriptor,
    unknown_option,
    missing_fields,
    invalid_access,
    invalid_access_states,
    signed_storage,
    odd_storage,
    noninteger_storage,
    duplicate_write,
    duplicate_match_all,
    duplicate_snapshot_match_all,
    named_group,
    non_tuple_group,
    empty_partition_write,
    unknown_field,
    invalid_field_member,
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const regilite = b.addModule("regilite", .{
        .root_source_file = b.path("src/regilite.zig"),
        .target = target,
        .optimize = optimize,
    });

    const test_step = b.step("test", "Run Regilite Zig tests");
    const tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/regilite.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const run_tests = b.addRunArtifact(tests);
    test_step.dependOn(&run_tests.step);

    const negative_step = b.step("test-negative", "Verify invalid register operations fail compilation");
    test_step.dependOn(negative_step);
    for ([_]bool{ false, true }) |partition| {
        for ([_]bool{ false, true }) |foreign_partition| {
            for (std.meta.tags(Operation)) |operation| {
                const options = b.addOptions();
                options.addOption(bool, "partition", partition);
                options.addOption(bool, "foreign_partition", foreign_partition);
                options.addOption(Operation, "operation", operation);
                // Match assignment diagnostics before their compiler-generated type names.
                const location: ?[]const u8 = switch (operation) {
                    .snapshot_assignment => "35:78",
                    .register_assignment => "39:46",
                    .field_assignment => "43:46",
                    else => null,
                };
                const expected = if (location) |line_column|
                    b.fmt("tests{c}compile_fail{c}foreign_field.zig:{s}: error: expected type ", .{
                        std.fs.path.sep, std.fs.path.sep, line_column,
                    })
                else
                    "field is not a member of this register";
                addCompileFailure(b, negative_step, regilite, target, optimize, options, .{
                    .name = b.fmt("foreign-{s}-{s}-{s}", .{
                        if (partition) "partition" else "default",
                        if (foreign_partition) "partition" else "default",
                        @tagName(operation),
                    }),
                    .source = "tests/compile_fail/foreign_field.zig",
                    .expected = expected,
                });
            }
        }
        for (std.meta.tags(Invalid)) |invalid| {
            if (invalid == .empty_partition_write and !partition) continue;
            const options = b.addOptions();
            options.addOption(bool, "partition", partition);
            options.addOption(Invalid, "invalid", invalid);
            const expected = switch (invalid) {
                .negative_offset, .noninteger_offset => "field offset must be a nonnegative integer",
                .outside_storage, .too_wide => "field extends beyond register storage",
                .zero_width => "field value width must not be zero",
                .invalid_value, .comptime_value => "field values must be bool, iN, uN, or unsigned-backed enums",
                .not_a_type => "field value_type must be a type",
                .signed_enum => "field enums must have an unsigned backing type",
                .obsolete_mask => "unknown register declaration option: mask",
                .missing_offset, .missing_type => "field declarations require value_type and offset",
                .overlap, .duplicate_write, .duplicate_match_all, .duplicate_snapshot_match_all => "register fields overlap",
                .unnamed_fields, .invalid_fields => "register fields must be named declarations",
                .invalid_descriptor => "register declarations must be named structs",
                .unknown_option => "unknown register declaration option: resett",
                .missing_fields => "register declarations require fields",
                .invalid_access, .invalid_access_states => "field access must provide BitState read_state and write_state",
                .signed_storage, .odd_storage, .noninteger_storage => "register storage must be u8, u16, u32, or u64",
                .named_group, .non_tuple_group => "register fields must be passed as a tuple",
                .empty_partition_write => "partition write requires at least one field",
                .unknown_field => "unknown register field: missing",
                .invalid_field_member => "field is not a member of this register",
            };
            addCompileFailure(b, negative_step, regilite, target, optimize, options, .{
                .name = b.fmt("invalid-{s}-{s}", .{ if (partition) "partition" else "default", @tagName(invalid) }),
                .source = "tests/compile_fail/invalid_declaration.zig",
                .expected = expected,
            });
        }
    }
}

fn addCompileFailure(
    b: *std.Build,
    step: *std.Build.Step,
    regilite: *std.Build.Module,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    options: *std.Build.Step.Options,
    case: struct { name: []const u8, source: []const u8, expected: []const u8 },
) void {
    const module = b.createModule(.{
        .root_source_file = b.path(case.source),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "regilite", .module = regilite }},
    });
    module.addOptions("case", options);
    const check = b.addObject(.{ .name = case.name, .root_module = module });
    check.expect_errors = if (std.mem.endsWith(u8, case.expected, "expected type "))
        .{ .starts_with = case.expected }
    else
        .{ .contains = case.expected };
    step.dependOn(&check.step);
}
