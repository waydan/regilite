const regilite = @import("regilite");
const case = @import("case");

const SignedEnum = enum(i2) { negative = -1, positive = 1 };
const Factory = if (case.partition) regilite.PartitionRegister else regilite.Register;
const schema = switch (case.invalid) {
    .negative_offset => .{ .fields = .{ .value = .{ .value_type = u2, .offset = -1 } } },
    .noninteger_offset => .{ .fields = .{ .value = .{ .value_type = u2, .offset = 1.5 } } },
    .outside_storage => .{ .fields = .{ .value = .{ .value_type = u2, .offset = 7 } } },
    .too_wide => .{ .fields = .{ .value = .{ .value_type = u9, .offset = 0 } } },
    .zero_width => .{ .fields = .{ .value = .{ .value_type = u0, .offset = 0 } } },
    .invalid_value => .{ .fields = .{ .value = .{ .value_type = f32, .offset = 0 } } },
    .comptime_value => .{ .fields = .{ .value = .{ .value_type = comptime_int, .offset = 0 } } },
    .not_a_type => .{ .fields = .{ .value = .{ .value_type = 2, .offset = 0 } } },
    .signed_enum => .{ .fields = .{ .value = .{ .value_type = SignedEnum, .offset = 0 } } },
    .obsolete_mask => .{ .fields = .{ .value = .{ .value_type = u2, .offset = 0, .mask = 3 } } },
    .missing_offset => .{ .fields = .{ .value = .{ .value_type = u2 } } },
    .missing_type => .{ .fields = .{ .value = .{ .offset = 0 } } },
    .overlap => .{ .fields = .{
        .value = .{ .value_type = u2, .offset = 0 },
        .other = .{ .value_type = bool, .offset = 1 },
    } },
    .unnamed_fields => .{ .fields = .{.{ .value_type = u2, .offset = 0 }} },
    .invalid_fields => .{ .fields = false },
    .invalid_descriptor => .{ .fields = .{ .value = false } },
    .unknown_option => .{ .fields = .{}, .resett = 0 },
    .missing_fields => .{ .reset = 0 },
    .invalid_access => .{ .fields = .{ .value = .{ .value_type = u2, .offset = 0, .access = u8 } } },
    .invalid_access_states => .{ .fields = .{ .value = .{
        .value_type = u2,
        .offset = 0,
        .access = struct {
            pub const read_state = 0;
            pub const write_state = 0;
        },
    } } },
    else => .{ .fields = .{ .value = .{ .value_type = u2, .offset = 0 } } },
};
const Storage = switch (case.invalid) {
    .signed_storage => i8,
    .odd_storage => u24,
    .noninteger_storage => bool,
    else => u8,
};
const Reg = Factory(struct {}, Storage, schema);

export fn misuse() void {
    var storage: Storage = if (Storage == bool) false else 0;
    var register = Reg.init(&storage);
    const Value = Reg.Field(.value);
    switch (case.invalid) {
        .duplicate_write => _ = register.write(.{ Value.init(1), Value.init(2) }),
        .duplicate_match_all => _ = register.matchAll(.{ Value.init(1), Value.init(2) }),
        .duplicate_snapshot_match_all => _ = register.captureState().matchAll(.{ Value.init(1), Value.init(2) }),
        .named_group => _ = register.write(.{ .value = Value.init(1) }),
        .non_tuple_group => _ = register.matchAny(Value.init(1)),
        .empty_partition_write => _ = register.write(.{}),
        .unknown_field => _ = Reg.Field(.missing),
        .invalid_field_member => _ = register.write(.{@as(u8, 1)}),
        else => _ = register.write(.{Value.init(1)}),
    }
}
