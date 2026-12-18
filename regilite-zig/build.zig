const std = @import("std");

const Operation = enum {
    snapshot_assignment,
    register_assignment,
};

const Invalid = enum {
    reserved_write,
    reserved_extract,
    reserved_match,
    read_only_write,
    write_only_extract,
    write_only_match,
    unknown_field,
    wrong_bool,
    wrong_integer,
    wrong_enum,
    out_of_range,
    empty_write,
    tuple_update,
    whole_layout_update,
    mixed_prohibited_write,
    invalid_layout,
    invalid_storage,
    invalid_field_type,
    unknown_access_field,
    invalid_access_policy,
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
        for (std.meta.tags(Invalid)) |invalid| {
            const options = b.addOptions();
            options.addOption(bool, "partition", partition);
            options.addOption(Invalid, "invalid", invalid);
            const expected = switch (invalid) {
                .reserved_write, .read_only_write, .mixed_prohibited_write => "register field is not writable",
                .reserved_extract, .reserved_match, .write_only_extract, .write_only_match => "register field is not readable",
                .unknown_field, .unknown_access_field => "unknown register field: missing",
                .wrong_bool, .wrong_integer, .wrong_enum => "src\\regilite.zig:252:30: error: expected type ",
                .out_of_range => "src\\regilite.zig:252:30: error: type 'u2' cannot represent integer value",
                .empty_write => "register writes must not be empty",
                .tuple_update => "register updates must be named structs",
                .whole_layout_update => "complete layout values",
                .invalid_layout => "register layout must be a packed struct",
                .invalid_storage => "register storage must be u8, u16, u32, or u64",
                .invalid_field_type => "field values must be bool, iN, uN, or unsigned-backed enums",
                .invalid_access_policy => "field access must provide BitState states and explicit capabilities",
            };
            addCompileFailure(b, negative_step, regilite, target, optimize, options, .{
                .name = b.fmt("invalid-{s}-{s}", .{ if (partition) "partition" else "default", @tagName(invalid) }),
                .source = "tests/compile_fail/invalid_operations.zig",
                .expected = expected,
            });
        }

        for ([_]bool{ false, true }) |foreign_partition| {
            for (std.meta.tags(Operation)) |operation| {
                const options = b.addOptions();
                options.addOption(bool, "partition", partition);
                options.addOption(bool, "foreign_partition", foreign_partition);
                options.addOption(Operation, "operation", operation);
                addCompileFailure(b, negative_step, regilite, target, optimize, options, .{
                    .name = b.fmt("nominal-{s}-{s}-{s}", .{
                        if (partition) "partition" else "default",
                        if (foreign_partition) "partition" else "default",
                        @tagName(operation),
                    }),
                    .source = "tests/compile_fail/foreign_field.zig",
                    .expected = if (operation == .snapshot_assignment)
                        "tests\\compile_fail\\foreign_field.zig:24:78: error: expected type "
                    else
                        "tests\\compile_fail\\foreign_field.zig:28:46: error: expected type ",
                });
            }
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
    if (std.mem.startsWith(u8, case.expected, "src\\") or
        std.mem.startsWith(u8, case.expected, "tests\\"))
    {
        check.expect_errors = .{ .starts_with = case.expected };
    } else {
        check.expect_errors = .{ .contains = case.expected };
    }
    step.dependOn(&check.step);
}
