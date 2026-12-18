const std = @import("std");

pub fn build(b: *std.Build) void {
    _ = b.addModule("regilite", .{
        .root_source_file = b.path("regilite-zig/src/regilite.zig"),
    });
}
