const regilite = @import("regilite");
const case = @import("case");

const Mode = enum(u2) { off = 0, on = 1 };
const OtherMode = enum(u2) { other = 0 };
const ReadOnlyPolicy = if (case.invalid == .invalid_access_policy)
    struct {
        pub const read_state = regilite.BitState.volatile_bits;
        pub const write_state = regilite.BitState.volatile_bits;
    }
else
    regilite.RO;

const NormalLayout = packed struct(u8) {
    unsigned: u2,
    enum_mode: Mode,
    ro: bool,
    wo: bool,
    toggle: bool,
    reserved: u1,
};
const BadFieldLayout = packed struct(u8) {
    nested: packed struct { bit: bool },
    rest: u7,
};
const Layout = if (case.invalid == .invalid_layout)
    extern struct { value: u8 }
else if (case.invalid == .invalid_storage)
    packed struct(i8) { value: i8 }
else if (case.invalid == .invalid_field_type)
    BadFieldLayout
else
    NormalLayout;

const AccessOptions = if (case.invalid == .unknown_access_field)
    .{ .missing = regilite.RW }
else if (case.invalid == .invalid_layout or case.invalid == .invalid_field_type)
    .{}
else
    .{
        .ro = ReadOnlyPolicy,
        .wo = regilite.WO,
        .reserved = regilite.Reserved,
    };
const Factory = if (case.partition) regilite.PartitionRegister else regilite.Register;
const Reg = Factory(Layout, .{ .access = AccessOptions });

export fn misuse(typed_integer: u8) void {
    var storage: Reg.storage_type = 0;
    var register = Reg.init(&storage);
    switch (case.invalid) {
        .reserved_write => _ = register.write(.{ .reserved = 1 }),
        .reserved_extract => _ = register.extract(.reserved),
        .reserved_match => _ = register.matchAll(.{ .reserved = 0 }),
        .read_only_write => _ = register.write(.{ .ro = true }),
        .write_only_extract => _ = register.extract(.wo),
        .write_only_match => _ = register.matchAll(.{ .wo = true }),
        .unknown_field => _ = register.write(.{ .missing = true }),
        .wrong_bool => _ = register.write(.{ .toggle = 2 }),
        .wrong_integer => _ = register.write(.{ .unsigned = typed_integer }),
        .wrong_enum => _ = register.write(.{ .enum_mode = OtherMode.other }),
        .out_of_range => _ = register.write(.{ .unsigned = 4 }),
        .empty_write => _ = register.write(.{}),
        .tuple_update => _ = register.write(.{@as(u1, 1)}),
        .whole_layout_update => {
            const image = NormalLayout{
                .unsigned = 0,
                .enum_mode = .off,
                .ro = false,
                .wo = false,
                .toggle = false,
                .reserved = 0,
            };
            _ = register.write(image);
        },
        .mixed_prohibited_write => _ = register.write(.{ .toggle = true, .ro = true }),
        else => _ = register.write(.{ .toggle = true }),
    }
}
