const std = @import("std");

pub const BitState = enum {
    zero,
    reset,
    volatile_bits,
};

pub fn AccessType(comptime always_reads: BitState, comptime safe_write: BitState) type {
    return struct {
        pub const read_state = always_reads;
        pub const write_state = safe_write;
    };
}

pub const WO = AccessType(.reset, .zero);
pub const RO = AccessType(.volatile_bits, .volatile_bits);
pub const W1C = AccessType(.volatile_bits, .zero);
pub const RW = AccessType(.volatile_bits, .volatile_bits);

fn validateStorage(comptime UInt: type) void {
    const info = @typeInfo(UInt);
    if (info != .int or info.int.signedness != .unsigned or
        (info.int.bits != 8 and info.int.bits != 16 and info.int.bits != 32 and info.int.bits != 64))
    {
        @compileError("register storage must be u8, u16, u32, or u64");
    }
}

fn validateKeys(comptime value: anytype, comptime allowed: []const []const u8) void {
    const info = @typeInfo(@TypeOf(value));
    if (info != .@"struct" or info.@"struct".is_tuple) {
        @compileError("register declarations must be named structs");
    }
    for (info.@"struct".field_names) |name| {
        var recognized = false;
        for (allowed) |key| {
            if (std.mem.eql(u8, name, key)) recognized = true;
        }
        if (!recognized) @compileError("unknown register declaration option: " ++ name);
    }
}

fn valueWidth(comptime Value: type) comptime_int {
    if (Value == bool) return 1;
    const info = @typeInfo(Value);
    const width = switch (info) {
        .int => |integer| integer.bits,
        .@"enum" => |enumeration| blk: {
            const tag = @typeInfo(enumeration.tag_type);
            if (tag != .int or tag.int.signedness != .unsigned) {
                @compileError("field enums must have an unsigned backing type");
            }
            break :blk tag.int.bits;
        },
        else => @compileError("field values must be bool, iN, uN, or unsigned-backed enums"),
    };
    if (width == 0) @compileError("field value width must not be zero");
    return width;
}

fn RawValue(comptime Value: type) type {
    return @Int(.unsigned, valueWidth(Value));
}

fn toRaw(comptime Value: type, value: Value) RawValue(Value) {
    if (Value == bool) return @intFromBool(value);
    return switch (@typeInfo(Value)) {
        .int => @bitCast(value),
        .@"enum" => @backingInt(value),
        else => unreachable,
    };
}

fn fromRaw(comptime Value: type, raw: RawValue(Value)) Value {
    if (Value == bool) return raw != 0;
    return switch (@typeInfo(Value)) {
        .int => @bitCast(raw),
        .@"enum" => @fromBackingInt(raw),
        else => unreachable,
    };
}

fn Descriptor(comptime UInt: type) type {
    return struct {
        value_type: type,
        access: type,
        offset: std.math.Log2Int(UInt),
        mask: UInt,
    };
}

fn descriptor(comptime UInt: type, comptime definition: anytype) Descriptor(UInt) {
    validateKeys(definition, &.{ "value_type", "offset", "access" });
    if (!@hasField(@TypeOf(definition), "value_type") or !@hasField(@TypeOf(definition), "offset")) {
        @compileError("field declarations require value_type and offset");
    }
    if (@TypeOf(definition.value_type) != type) @compileError("field value_type must be a type");
    const Value = definition.value_type;
    const width = valueWidth(Value);
    const offset = definition.offset;
    const offset_info = @typeInfo(@TypeOf(offset));
    if (offset_info != .int and offset_info != .comptime_int) {
        @compileError("field offset must be a nonnegative integer");
    }
    if (offset < 0) @compileError("field offset must be a nonnegative integer");
    if (width > @bitSizeOf(UInt) or offset > @bitSizeOf(UInt) - width) {
        @compileError("field extends beyond register storage");
    }
    const Access = if (@hasField(@TypeOf(definition), "access")) definition.access else RW;
    if (@TypeOf(Access) != type) @compileError("field access must be a policy type");
    switch (@typeInfo(Access)) {
        .@"struct", .@"union", .@"enum", .@"opaque" => {},
        else => @compileError("field access must provide BitState read_state and write_state"),
    }
    if (!@hasDecl(Access, "read_state") or !@hasDecl(Access, "write_state") or
        @TypeOf(Access.read_state) != BitState or @TypeOf(Access.write_state) != BitState)
    {
        @compileError("field access must provide BitState read_state and write_state");
    }
    return .{
        .value_type = Value,
        .access = Access,
        .offset = @intCast(offset),
        .mask = @as(UInt, std.math.maxInt(RawValue(Value))) << @intCast(offset),
    };
}

fn Masks(comptime UInt: type) type {
    return struct {
        members: UInt = 0,
        reserved: UInt = 0,
        safe_zero: UInt = 0,
        safe_reset: UInt = 0,
        reads_zero: UInt = 0,
        reads_reset: UInt = 0,
    };
}

fn fieldNames(comptime definitions: anytype) []const [:0]const u8 {
    const info = @typeInfo(@TypeOf(definitions));
    if (info != .@"struct" or info.@"struct".is_tuple) {
        @compileError("register fields must be named declarations");
    }
    return info.@"struct".field_names;
}

fn normalizeFields(comptime UInt: type, comptime definitions: anytype) [fieldNames(definitions).len]Descriptor(UInt) {
    @setEvalBranchQuota(10_000);
    var layouts: [fieldNames(definitions).len]Descriptor(UInt) = undefined;
    for (fieldNames(definitions), 0..) |name, index| {
        layouts[index] = descriptor(UInt, @field(definitions, name));
    }
    return layouts;
}

fn fieldMasks(comptime UInt: type, comptime layouts: []const Descriptor(UInt)) Masks(UInt) {
    var masks = Masks(UInt){};
    for (layouts) |field| {
        if ((masks.members & field.mask) != 0) @compileError("register fields overlap");
        masks.members |= field.mask;
        if (field.access.write_state == .zero) masks.safe_zero |= field.mask;
        if (field.access.write_state == .reset) masks.safe_reset |= field.mask;
        if (field.access.read_state == .zero) masks.reads_zero |= field.mask;
        if (field.access.read_state == .reset) masks.reads_reset |= field.mask;
    }
    masks.reserved = ~masks.members;
    masks.safe_reset |= masks.reserved;
    masks.reads_reset |= masks.reserved;
    return masks;
}

fn tupleTypes(comptime Values: type) []const type {
    const info = @typeInfo(Values);
    if (info != .@"struct" or !info.@"struct".is_tuple) {
        @compileError("register fields must be passed as a tuple");
    }
    return info.@"struct".field_types;
}

fn Composite(comptime UInt: type) type {
    return struct {
        mask: UInt = 0,
        bits: UInt = 0,
    };
}

fn combine(comptime UInt: type, values: anytype) Composite(UInt) {
    var result = Composite(UInt){};
    inline for (values) |field| {
        result.mask |= @TypeOf(field).mask;
        result.bits |= field.rawBits();
    }
    return result;
}

pub const WriteKind = enum {
    overwrite,
    read_modify_write,
};

fn partitionBytes(comptime UInt: type, comptime mask: UInt) comptime_int {
    if (mask == 0) @compileError("partition write requires at least one field");
    const first_byte = @ctz(mask) / 8;
    const last_byte = (@bitSizeOf(UInt) - 1 - @clz(mask)) / 8;
    var byte_count = 1;
    while (first_byte / byte_count != last_byte / byte_count) : (byte_count *= 2) {}
    return byte_count;
}

fn WriteReceipt(comptime UInt: type) type {
    return struct {
        pub const value_type = UInt;
        stored_address: usize,

        pub fn address(self: @This()) usize {
            return self.stored_address;
        }
    };
}

pub fn Register(comptime Identity: type, comptime UInt: type, comptime options: anytype) type {
    return RegisterImpl(Identity, UInt, options, false);
}

pub fn PartitionRegister(comptime Identity: type, comptime UInt: type, comptime options: anytype) type {
    return RegisterImpl(Identity, UInt, options, true);
}

fn RegisterImpl(comptime Identity: type, comptime UInt: type, comptime options: anytype, comptime partition: bool) type {
    validateStorage(UInt);
    validateKeys(options, &.{ "reset", "fields" });
    if (!@hasField(@TypeOf(options), "fields")) @compileError("register declarations require fields");
    const definitions = options.fields;
    const layouts = normalizeFields(UInt, definitions);
    const masks = fieldMasks(UInt, &layouts);
    const reset: UInt = if (@hasField(@TypeOf(options), "reset")) options.reset else 0;

    return struct {
        const Self = @This();

        pub const identity_type = Identity;
        pub const storage_type = UInt;

        pointer: *volatile UInt,

        pub fn Field(comptime name: anytype) type {
            for (@typeInfo(@TypeOf(definitions)).@"struct".field_names, 0..) |field_name, index| {
                if (std.mem.eql(u8, @tagName(name), field_name)) return FieldAt(index);
            }
            @compileError("unknown register field: " ++ @tagName(name));
        }

        fn FieldAt(comptime index: usize) type {
            const layout = layouts[index];
            const Value = layout.value_type;
            return struct {
                pub const register_type = Self;
                pub const field_name = @typeInfo(@TypeOf(definitions)).@"struct".field_names[index];
                pub const value_type = Value;
                pub const access = layout.access;
                pub const mask = layout.mask;
                pub const offset = layout.offset;
                pub const value_mask: RawValue(Value) = std.math.maxInt(RawValue(Value));

                value: Value,

                pub fn init(value: Value) @This() {
                    return .{ .value = value };
                }

                pub fn rawValue(self: @This()) RawValue(Value) {
                    return toRaw(Value, self.value);
                }

                pub fn rawBits(self: @This()) UInt {
                    return @as(UInt, self.rawValue()) << offset;
                }
            };
        }

        fn validateMember(comptime FieldType: type) void {
            for (0..layouts.len) |index| {
                if (FieldType == FieldAt(index)) return;
            }
            @compileError("field is not a member of this register");
        }

        fn validateFields(comptime Values: type, comptime require_disjoint: bool) UInt {
            @setEvalBranchQuota(10_000);
            var seen: UInt = 0;
            for (tupleTypes(Values)) |FieldType| {
                validateMember(FieldType);
                if (require_disjoint and (seen & FieldType.mask) != 0) {
                    @compileError("register fields overlap");
                }
                seen |= FieldType.mask;
            }
            return seen;
        }

        pub const Snapshot = struct {
            raw_state: UInt,

            pub fn raw(self: Snapshot) UInt {
                return self.raw_state;
            }

            pub fn extract(self: Snapshot, comptime FieldType: type) FieldType.value_type {
                comptime validateMember(FieldType);
                const field_value = (self.raw_state & FieldType.mask) >> FieldType.offset;
                return fromRaw(FieldType.value_type, @intCast(field_value));
            }

            pub fn match(self: Snapshot, field: anytype) bool {
                comptime validateMember(@TypeOf(field));
                return self.extract(@TypeOf(field)) == field.value;
            }

            pub fn matchAll(self: Snapshot, fields: anytype) bool {
                comptime _ = validateFields(@TypeOf(fields), true);
                const joined = combine(UInt, fields);
                return (self.raw_state & joined.mask) == joined.bits;
            }

            pub fn matchAny(self: Snapshot, fields: anytype) bool {
                comptime _ = validateFields(@TypeOf(fields), false);
                inline for (fields) |field| {
                    if (self.match(field)) return true;
                }
                return false;
            }
        };

        pub fn init(pointer: *volatile UInt) Self {
            return .{ .pointer = pointer };
        }

        pub fn rawRead(self: *const Self) UInt {
            return self.pointer.*;
        }

        pub fn rawWrite(self: *Self, state: UInt) void {
            self.pointer.* = state;
        }

        pub fn captureState(self: *const Self) Snapshot {
            return .{ .raw_state = self.pointer.* };
        }

        pub fn extract(self: *const Self, comptime FieldType: type) FieldType.value_type {
            return self.captureState().extract(FieldType);
        }

        pub fn match(self: *const Self, field: anytype) bool {
            return self.captureState().match(field);
        }

        pub fn matchAll(self: *const Self, fields: anytype) bool {
            return self.captureState().matchAll(fields);
        }

        pub fn matchAny(self: *const Self, fields: anytype) bool {
            return self.captureState().matchAny(fields);
        }

        fn WriteResult(comptime Values: type) type {
            const mask = validateFields(Values, true);
            return if (partition) WriteReceipt(@Int(.unsigned, partitionBytes(UInt, mask) * 8)) else WriteKind;
        }

        pub fn write(self: *Self, fields: anytype) WriteResult(@TypeOf(fields)) {
            const static_mask = comptime validateFields(@TypeOf(fields), true);
            const joined = combine(UInt, fields);
            if (partition) {
                const byte_count = comptime partitionBytes(UInt, static_mask);
                const block_offset = comptime (@ctz(static_mask) / 8 / byte_count) * byte_count;
                const shift: std.math.Log2Int(UInt) = block_offset * 8;
                const BlockUInt = @Int(.unsigned, byte_count * 8);
                const block_address = @intFromPtr(self.pointer) + block_offset;
                const block_pointer: *volatile BlockUInt = @ptrFromInt(block_address);
                const partition_mask: BlockUInt = @intCast(joined.mask >> shift);
                const partition_bits: BlockUInt = @intCast(joined.bits >> shift);
                const previous = block_pointer.*;
                block_pointer.* = (previous & ~partition_mask) | partition_bits;
                return .{ .stored_address = block_address };
            }

            const can_overwrite = (joined.mask | masks.reserved | masks.safe_zero | masks.safe_reset) == std.math.maxInt(UInt);
            if (can_overwrite) {
                const reset_bits = reset & masks.safe_reset & ~joined.mask;
                self.pointer.* = joined.bits | reset_bits;
                return .overwrite;
            }

            const keep_mask = ~(joined.mask | masks.safe_zero) | masks.reads_zero |
                (masks.reads_reset & ~reset);
            const previous = self.pointer.*;
            self.pointer.* = (previous & keep_mask) | joined.bits;
            return .read_modify_write;
        }
    };
}

test "partition writes use the smallest aligned byte access" {
    const Reg = PartitionRegister(struct {}, u32, .{ .fields = .{
        .nibble = .{ .value_type = u4, .offset = 8 },
    } });
    const Nibble = Reg.Field(.nibble);
    var storage: u32 = 0xaabb_ccdd;
    var register = Reg.init(&storage);
    const write = register.write(.{Nibble.init(5)});

    try std.testing.expectEqual(u8, @TypeOf(write).value_type);
    try std.testing.expectEqual(@intFromPtr(&storage) + 1, write.address());
    try std.testing.expectEqual(@as(u32, 0xaabb_c5dd), storage);
}

test "partition writes widen to an aligned halfword when fields span bytes" {
    const Reg = PartitionRegister(struct {}, u32, .{ .fields = .{
        .spanning = .{ .value_type = u9, .offset = 4 },
    } });
    const Spanning = Reg.Field(.spanning);
    var storage: u32 = 0xaabb_ccdd;
    var register = Reg.init(&storage);
    const write = register.write(.{Spanning.init(0x12)});

    try std.testing.expectEqual(u16, @TypeOf(write).value_type);
    try std.testing.expectEqual(@intFromPtr(&storage), write.address());
    try std.testing.expectEqual(@as(u32, 0xaabb_c12d), storage);
}

test "fields retain sized values and register-assigned metadata" {
    const Reg = Register(struct {}, u8, .{ .fields = .{
        .enable = .{ .value_type = bool, .offset = 2, .access = W1C },
        .mode = .{ .value_type = u2, .offset = 4 },
    } });
    const Enable = Reg.Field(.enable);
    const enable = Enable.init(true);

    try std.testing.expectEqual(u1, @TypeOf(enable.rawValue()));
    try std.testing.expectEqual(u1, @TypeOf(Enable.value_mask));
    try std.testing.expectEqual(u8, @TypeOf(enable.rawBits()));
    try std.testing.expectEqual(@as(u8, 0x04), enable.rawBits());
    try std.testing.expectEqual(@as(u3, 2), Enable.offset);
    try std.testing.expectEqual(u8, @TypeOf(Enable.mask));
    try std.testing.expectEqual(@as(u8, 0x04), Enable.mask);
    try std.testing.expectEqual(Reg, Enable.register_type);
    try std.testing.expectEqual(W1C, Enable.access);
    try std.testing.expectEqual(u2, Reg.Field(.mode).value_type);
    try std.testing.expectEqual(RW, Reg.Field(.mode).access);
}

test "snapshots extract fields and match field groups" {
    inline for (.{ Register, PartitionRegister }) |Factory| {
        const Reg = Factory(struct {}, u8, .{ .fields = .{
            .low = .{ .value_type = u2, .offset = 0 },
            .high = .{ .value_type = bool, .offset = 7 },
        } });
        const Low = Reg.Field(.low);
        const High = Reg.Field(.high);
        var storage: u8 = 0x82;
        const register = Reg.init(&storage);
        const snapshot = register.captureState();

        try std.testing.expectEqual(@as(u2, 2), register.extract(Low));
        try std.testing.expect(register.match(High.init(true)));
        try std.testing.expect(register.matchAll(.{ Low.init(2), High.init(true) }));
        try std.testing.expect(register.matchAny(.{ Low.init(1), High.init(true) }));
        storage = 0;
        try std.testing.expectEqual(@as(u8, 0x82), snapshot.raw());
        try std.testing.expectEqual(@as(u2, 2), snapshot.extract(Low));
        try std.testing.expect(snapshot.match(High.init(true)));
        try std.testing.expect(snapshot.matchAll(.{ Low.init(2), High.init(true) }));
        try std.testing.expect(snapshot.matchAny(.{ Low.init(1), High.init(true) }));
        try std.testing.expect(!snapshot.matchAny(.{ Low.init(1), High.init(false) }));
        try std.testing.expect(snapshot.matchAny(.{ Low.init(1), Low.init(2) }));
        try std.testing.expect(snapshot.matchAll(.{}));
        try std.testing.expect(!snapshot.matchAny(.{}));
    }
}

test "writes overwrite when nonvolatile bits have safe write policies" {
    const Reg = Register(struct {}, u8, .{ .reset = 0x10, .fields = .{
        .clear = .{ .value_type = bool, .offset = 0, .access = W1C },
        .a = .{ .value_type = bool, .offset = 1 },
        .b = .{ .value_type = bool, .offset = 2 },
        .write_only = .{ .value_type = u3, .offset = 5, .access = WO },
    } });
    var storage: u8 = 0xff;
    var register = Reg.init(&storage);

    try std.testing.expectEqual(WriteKind.overwrite, register.write(.{
        Reg.Field(.a).init(false),
        Reg.Field(.b).init(true),
    }));
    try std.testing.expectEqual(@as(u8, 0x14), storage);
}

test "read modify write preserves volatile fields and clears safe-zero bits" {
    const Reg = Register(struct {}, u8, .{ .reset = 0x10, .fields = .{
        .clear = .{ .value_type = bool, .offset = 0, .access = W1C },
        .read_write = .{ .value_type = bool, .offset = 1 },
        .write_only = .{ .value_type = u3, .offset = 5, .access = WO },
    } });
    var storage: u8 = 0xab;
    var register = Reg.init(&storage);

    try std.testing.expectEqual(WriteKind.read_modify_write, register.write(.{
        Reg.Field(.write_only).init(3),
    }));
    try std.testing.expectEqual(@as(u8, 0xea), storage);
}

test "full-width and highest-bit fields use their register storage size" {
    @setEvalBranchQuota(10_000);
    inline for (.{ Register, PartitionRegister }) |Factory| {
        inline for (.{ u8, u16, u32, u64 }) |UInt| {
            const Full = Factory(struct {}, UInt, .{ .fields = .{
                .value = .{ .value_type = UInt, .offset = 0 },
            } });
            const Value = Full.Field(.value);
            var storage: UInt = 0;
            var full = Full.init(&storage);
            const receipt = full.write(.{Value.init(std.math.maxInt(UInt))});
            if (Factory == PartitionRegister) {
                try std.testing.expectEqual(UInt, @TypeOf(receipt).value_type);
                try std.testing.expectEqual(@intFromPtr(&storage), receipt.address());
            } else {
                try std.testing.expectEqual(WriteKind.overwrite, receipt);
            }
            try std.testing.expectEqual(std.math.maxInt(UInt), storage);
            try std.testing.expectEqual(UInt, @TypeOf(Value.mask));
            try std.testing.expectEqual(UInt, @TypeOf(Value.init(0).rawBits()));
            try std.testing.expectEqual(std.math.maxInt(UInt), Value.mask);
            try std.testing.expectEqual(std.math.maxInt(UInt), full.extract(Value));

            const High = Factory(struct {}, UInt, .{ .fields = .{
                .flag = .{ .value_type = u1, .offset = @bitSizeOf(UInt) - 1 },
            } });
            const Flag = High.Field(.flag);
            storage = 0;
            var high = High.init(&storage);
            _ = high.write(.{Flag.init(1)});
            try std.testing.expectEqual(@as(UInt, 1) << (@bitSizeOf(UInt) - 1), storage);
            try std.testing.expectEqual(@as(u1, 1), high.extract(Flag));
        }
    }
}

test "signed fields round trip without modifying neighboring fields" {
    @setEvalBranchQuota(10_000);
    inline for (.{ Register, PartitionRegister }) |Factory| {
        const Reg = Factory(struct {}, u8, .{ .fields = .{
            .low = .{ .value_type = u2, .offset = 0 },
            .trim = .{ .value_type = i3, .offset = 2 },
            .high = .{ .value_type = u3, .offset = 5 },
        } });
        const Trim = Reg.Field(.trim);
        var storage: u8 = 0xa3;
        var register = Reg.init(&storage);
        inline for (.{ @as(i3, -4), @as(i3, -2), @as(i3, -1), @as(i3, 0), @as(i3, 3) }) |value| {
            _ = register.write(.{Trim.init(value)});
            try std.testing.expectEqual(@as(u8, 0xa3) | (@as(u8, @as(u3, @bitCast(value))) << 2), storage);
            try std.testing.expectEqual(value, register.extract(Trim));
            const snapshot = register.captureState();
            try std.testing.expectEqual(value, snapshot.extract(Trim));
            try std.testing.expect(snapshot.match(Trim.init(value)));
            try std.testing.expect(snapshot.matchAll(.{Trim.init(value)}));
        }

        inline for (.{ i1, i8, i16, i32, i64 }) |Signed| {
            const UInt = @Int(.unsigned, @max(8, @bitSizeOf(Signed)));
            const Full = Factory(struct {}, UInt, .{ .fields = .{
                .signed = .{ .value_type = Signed, .offset = 0 },
            } });
            var full_storage: UInt = 0;
            var full = Full.init(&full_storage);
            inline for (.{ std.math.minInt(Signed), std.math.maxInt(Signed) }) |value| {
                _ = full.write(.{Full.Field(.signed).init(value)});
                try std.testing.expectEqual(value, full.extract(Full.Field(.signed)));
                try std.testing.expectEqual(value, full.captureState().extract(Full.Field(.signed)));
            }
        }
    }
}

test "unsigned-backed enums preserve typed and unnamed values" {
    const Mode = enum(u2) { off = 0, on = 1, _ };
    inline for (.{ Register, PartitionRegister }) |Factory| {
        const Reg = Factory(struct {}, u8, .{ .fields = .{
            .mode = .{ .value_type = Mode, .offset = 3 },
        } });
        var storage: u8 = 0;
        var register = Reg.init(&storage);
        const ModeField = Reg.Field(.mode);
        inline for (.{ Mode.on, @as(Mode, @fromBackingInt(@as(u2, 3))) }) |value| {
            _ = register.write(.{ModeField.init(value)});
            try std.testing.expectEqual(@as(u8, @backingInt(value)) << 3, storage);
            try std.testing.expectEqual(value, register.extract(ModeField));
            try std.testing.expect(register.captureState().match(ModeField.init(value)));
        }

        const Inferred = enum { off, on };
        const InferredReg = Factory(struct {}, u8, .{ .fields = .{
            .mode = .{ .value_type = Inferred, .offset = 7 },
        } });
        var inferred_storage: u8 = 0;
        var inferred_register = InferredReg.init(&inferred_storage);
        _ = inferred_register.write(.{InferredReg.Field(.mode).init(.on)});
        try std.testing.expectEqual(@as(u8, 0x80), inferred_storage);
        try std.testing.expectEqual(Inferred.on, inferred_register.extract(InferredReg.Field(.mode)));
    }
}

test "register identities and field names isolate identical layouts" {
    const definitions = .{ .fields = .{
        .low = .{ .value_type = u2, .offset = 0 },
        .high = .{ .value_type = u2, .offset = 4 },
    } };
    const Identity = struct {};
    const A = Register(Identity, u8, definitions);
    const B = Register(struct {}, u8, definitions);
    const Partition = PartitionRegister(Identity, u8, definitions);
    try std.testing.expect(A != B);
    try std.testing.expect(A.Field(.low) != B.Field(.low));
    try std.testing.expect(A.Field(.low) != A.Field(.high));
    try std.testing.expect(A.Field(.low) != Partition.Field(.low));
    try std.testing.expect(A.Snapshot != B.Snapshot);
    try std.testing.expect(A.Snapshot != Partition.Snapshot);
    try std.testing.expectEqual(A, Register(Identity, u8, definitions));

    inline for (.{ Register, PartitionRegister }) |Factory| {
        const First = Factory(Identity, u8, definitions);
        const Second = Factory(struct {}, u8, definitions);
        var first_storage: u8 = 0;
        var second_storage: u8 = 0x22;
        var another_storage: u8 = 0;
        var first = First.init(&first_storage);
        var second = Second.init(&second_storage);
        var another = First.init(&another_storage);
        const value = First.Field(.high).init(3);
        _ = first.write(.{value});
        _ = another.write(.{value});
        try std.testing.expectEqual(@as(u8, 0x30), first_storage);
        try std.testing.expectEqual(@as(u8, 0x30), another_storage);
        try std.testing.expectEqual(@as(u8, 0x22), second_storage);
        _ = second.write(.{Second.Field(.low).init(1)});
        try std.testing.expectEqual(@as(u8, 0x21), second_storage);
        try std.testing.expectEqual(@as(u8, 0x30), first_storage);
    }
}
