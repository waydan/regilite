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

fn maxValue(comptime T: type) u64 {
    if (T == bool) return 1;

    return switch (@typeInfo(T)) {
        .int => |info| blk: {
            if (info.signedness != .unsigned or info.bits > 64) {
                @compileError("field values must be unsigned integers, bools, or unsigned enums");
            }
            if (info.bits == 64) break :blk ~@as(u64, 0);
            break :blk (@as(u64, 1) << @intCast(info.bits)) - 1;
        },
        .@"enum" => |info| maxValue(info.tag_type),
        else => @compileError("field values must be unsigned integers, bools, or unsigned enums"),
    };
}

fn toRaw(comptime T: type, value: T) u64 {
    if (T == bool) return @intFromBool(value);
    return switch (@typeInfo(T)) {
        .int => @intCast(value),
        .@"enum" => @intCast(@backingInt(value)),
        else => unreachable,
    };
}

fn fromRaw(comptime T: type, raw: u64) T {
    if (T == bool) return raw != 0;
    return switch (@typeInfo(T)) {
        .int => @intCast(raw),
        .@"enum" => |info| @fromBackingInt(@as(info.tag_type, @intCast(raw))),
        else => unreachable,
    };
}

pub fn Field(comptime Value: type, comptime mask_value: u64) type {
    return FieldWithAccess(Value, mask_value, RW);
}

pub fn FieldWithAccess(comptime Value: type, comptime mask_value: u64, comptime Access: type) type {
    if (mask_value == 0) @compileError("field mask must not be zero");
    const bit_offset: u6 = @intCast(@ctz(mask_value));
    if ((mask_value >> bit_offset) > maxValue(Value)) {
        @compileError("field mask exceeds its value type");
    }

    return struct {
        const Self = @This();

        pub const value_type = Value;
        pub const access = Access;
        pub const mask = mask_value;
        pub const offset = bit_offset;
        pub const value_mask = mask_value >> bit_offset;

        value: Value,

        pub fn init(value: Value) Self {
            std.debug.assert((toRaw(Value, value) & ~value_mask) == 0);
            return .{ .value = value };
        }

        pub fn rawValue(self: Self) u64 {
            return toRaw(Value, self.value);
        }

        pub fn rawBits(self: Self) u64 {
            return self.rawValue() << offset;
        }
    };
}

fn fullMask(comptime UInt: type) u64 {
    const bit_count = @bitSizeOf(UInt);
    if (bit_count == 64) return ~@as(u64, 0);
    return (@as(u64, 1) << @intCast(bit_count)) - 1;
}

fn validateStorage(comptime UInt: type) void {
    const info = @typeInfo(UInt);
    if (info != .int or info.int.signedness != .unsigned or
        (info.int.bits != 8 and info.int.bits != 16 and info.int.bits != 32 and info.int.bits != 64))
    {
        @compileError("register storage must be u8, u16, u32, or u64");
    }
}

const Masks = struct {
    members: u64 = 0,
    reserved: u64 = 0,
    safe_zero: u64 = 0,
    safe_reset: u64 = 0,
    reads_zero: u64 = 0,
    reads_reset: u64 = 0,
};

fn fieldMasks(comptime field_types: anytype, comptime UInt: type) Masks {
    var masks = Masks{};
    inline for (field_types) |FieldType| {
        masks.members |= FieldType.mask;
        if (FieldType.access.write_state == .zero) masks.safe_zero |= FieldType.mask;
        if (FieldType.access.write_state == .reset) masks.safe_reset |= FieldType.mask;
        if (FieldType.access.read_state == .zero) masks.reads_zero |= FieldType.mask;
        if (FieldType.access.read_state == .reset) masks.reads_reset |= FieldType.mask;
    }
    masks.reserved = fullMask(UInt) & ~masks.members;
    masks.safe_reset |= masks.reserved;
    masks.reads_reset |= masks.reserved;
    return masks;
}

fn validateFields(comptime field_types: anytype, comptime values_type: type, comptime require_disjoint: bool) void {
    const value_fields = switch (@typeInfo(values_type)) {
        .@"struct" => |info| info.field_types,
        else => @compileError("register fields must be passed as a tuple"),
    };
    comptime var seen: u64 = 0;
    inline for (value_fields) |FieldType| {
        comptime var is_member = false;
        inline for (field_types) |MemberType| {
            if (FieldType == MemberType) is_member = true;
        }
        if (!is_member) @compileError("field is not a member of this register");
        if (require_disjoint and (seen & FieldType.mask) != 0) {
            @compileError("register fields overlap");
        }
        seen |= FieldType.mask;
    }
}

const Composite = struct {
    mask: u64 = 0,
    bits: u64 = 0,
};

fn combine(values: anytype) Composite {
    var result = Composite{};
    inline for (0..values.len) |index| {
        const field = values[index];
        result.mask |= @TypeOf(field).mask;
        result.bits |= field.rawBits();
    }
    return result;
}

pub const WriteKind = enum {
    overwrite,
    read_modify_write,
};

pub fn Register(comptime UInt: type, comptime reset: UInt, comptime FieldTypes: anytype) type {
    validateStorage(UInt);
    comptime {
        var seen: u64 = 0;
        for (FieldTypes) |FieldType| {
            if ((seen & FieldType.mask) != 0) @compileError("register fields overlap");
            seen |= FieldType.mask;
        }
    }

    const masks = fieldMasks(FieldTypes, UInt);
    const register_mask = fullMask(UInt);

    return struct {
        const Self = @This();

        pub const storage_type = UInt;
        pub const field_types = FieldTypes;

        pointer: *volatile UInt,

        pub const Snapshot = struct {
            raw_state: UInt,

            pub fn raw(self: Snapshot) UInt {
                return self.raw_state;
            }

            pub fn extract(self: Snapshot, comptime FieldType: type) FieldType.value_type {
                comptime validateFields(FieldTypes, @TypeOf(.{@as(FieldType, undefined)}), false);
                const field_value = (@as(u64, self.raw_state) & FieldType.mask) >> FieldType.offset;
                return fromRaw(FieldType.value_type, field_value);
            }

            pub fn match(self: Snapshot, field: anytype) bool {
                const FieldType = @TypeOf(field);
                comptime validateFields(FieldTypes, @TypeOf(.{@as(FieldType, undefined)}), false);
                return self.extract(FieldType) == field.value;
            }

            pub fn matchAll(self: Snapshot, fields: anytype) bool {
                comptime validateFields(FieldTypes, @TypeOf(fields), true);
                const joined = combine(fields);
                return (@as(u64, self.raw_state) & joined.mask) == joined.bits;
            }

            pub fn matchAny(self: Snapshot, fields: anytype) bool {
                comptime validateFields(FieldTypes, @TypeOf(fields), false);
                inline for (0..fields.len) |index| {
                    if (self.match(fields[index])) return true;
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

        pub fn write(self: *Self, fields: anytype) WriteKind {
            comptime validateFields(FieldTypes, @TypeOf(fields), true);
            const joined = combine(fields);
            const can_overwrite = (joined.mask | masks.reserved | masks.safe_zero | masks.safe_reset) == register_mask;

            if (can_overwrite) {
                const reset_bits = @as(u64, reset) & masks.safe_reset & ~joined.mask;
                self.pointer.* = @truncate(joined.bits | reset_bits);
                return .overwrite;
            }

            const clear_mask = joined.mask | masks.safe_zero;
            const keep_mask = ((~clear_mask) & register_mask) | masks.reads_zero |
                (masks.reads_reset & ~@as(u64, reset));
            const previous = @as(u64, self.pointer.*);
            self.pointer.* = @truncate((previous & keep_mask) | joined.bits);
            return .read_modify_write;
        }
    };
}

fn tupleMask(comptime field_types: anytype, comptime values_type: type) u64 {
    const value_fields = switch (@typeInfo(values_type)) {
        .@"struct" => |info| info.field_types,
        else => @compileError("register fields must be passed as a tuple"),
    };
    var mask: u64 = 0;
    inline for (value_fields) |FieldType| mask |= FieldType.mask;
    _ = field_types;
    return mask;
}

fn partitionBytes(comptime mask: u64) u8 {
    if (mask == 0) @compileError("partition mask must not be zero");
    const first_byte: u8 = @intCast(@ctz(mask) / 8);
    const last_byte: u8 = @intCast((63 - @clz(mask)) / 8);
    var byte_count: u8 = 1;
    while (byte_count < 8 and first_byte / byte_count != last_byte / byte_count) : (byte_count *= 2) {}
    return byte_count;
}

fn UIntForBytes(comptime byte_count: u8) type {
    return switch (byte_count) {
        1 => u8,
        2 => u16,
        4 => u32,
        8 => u64,
        else => @compileError("unsupported partition width"),
    };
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

fn WriteReceiptFor(comptime field_types: anytype, comptime values_type: type) type {
    return WriteReceipt(UIntForBytes(partitionBytes(tupleMask(field_types, values_type))));
}

pub fn PartitionRegister(comptime UInt: type, comptime reset: UInt, comptime FieldTypes: anytype) type {
    const Base = Register(UInt, reset, FieldTypes);

    return struct {
        const Self = @This();

        base: Base,

        pub fn init(pointer: *volatile UInt) Self {
            return .{ .base = Base.init(pointer) };
        }

        pub fn rawRead(self: *const Self) UInt {
            return self.base.rawRead();
        }

        pub fn rawWrite(self: *Self, state: UInt) void {
            self.base.rawWrite(state);
        }

        pub fn captureState(self: *const Self) Base.Snapshot {
            return self.base.captureState();
        }

        pub fn extract(self: *const Self, comptime FieldType: type) FieldType.value_type {
            return self.base.extract(FieldType);
        }

        pub fn match(self: *const Self, field: anytype) bool {
            return self.base.match(field);
        }

        pub fn matchAll(self: *const Self, fields: anytype) bool {
            return self.base.matchAll(fields);
        }

        pub fn matchAny(self: *const Self, fields: anytype) bool {
            return self.base.matchAny(fields);
        }

        pub fn write(self: *Self, fields: anytype) WriteReceiptFor(FieldTypes, @TypeOf(fields)) {
            comptime validateFields(FieldTypes, @TypeOf(fields), true);
            const joined = combine(fields);
            const static_mask = comptime tupleMask(FieldTypes, @TypeOf(fields));
            const byte_count = comptime partitionBytes(static_mask);
            const block_offset = (@as(usize, @intCast(@ctz(static_mask) / 8)) / byte_count) * byte_count;
            const shift = block_offset * 8;
            const BlockUInt = UIntForBytes(byte_count);
            const block_address = @intFromPtr(self.base.pointer) + block_offset;
            const block_pointer: *volatile BlockUInt = @ptrFromInt(block_address);
            const partition_mask = (joined.mask >> @intCast(shift)) & fullMask(BlockUInt);
            const partition_bits = (joined.bits >> @intCast(shift)) & fullMask(BlockUInt);
            const previous = @as(u64, block_pointer.*);
            block_pointer.* = @truncate((previous & ~partition_mask) | partition_bits);
            return .{ .stored_address = block_address };
        }
    };
}

test "partition writes use the smallest aligned byte access" {
    const Nibble = Field(u8, 0x0f00);
    const Reg = PartitionRegister(u32, 0, .{Nibble});
    var storage: u32 = 0xaabb_ccdd;
    var register = Reg.init(&storage);
    const write = register.write(.{Nibble.init(5)});

    try std.testing.expectEqual(u8, @TypeOf(write).value_type);
    try std.testing.expectEqual(@intFromPtr(&storage) + 1, write.address());
    try std.testing.expectEqual(@as(u32, 0xaabb_c5dd), storage);
}

test "partition writes widen to an aligned halfword when fields span bytes" {
    const Spanning = Field(u16, 0x1ff0);
    const Reg = PartitionRegister(u32, 0, .{Spanning});
    var storage: u32 = 0xaabb_ccdd;
    var register = Reg.init(&storage);
    const write = register.write(.{Spanning.init(0x12)});

    try std.testing.expectEqual(u16, @TypeOf(write).value_type);
    try std.testing.expectEqual(@intFromPtr(&storage), write.address());
    try std.testing.expectEqual(@as(u32, 0xaabb_c12d), storage);
}

test "fields retain type, mask, offset, and access metadata" {
    const Enable = FieldWithAccess(bool, 0x04, W1C);
    const enable = Enable.init(true);

    try std.testing.expectEqual(@as(u64, 0x04), enable.rawBits());
    try std.testing.expectEqual(@as(u6, 2), Enable.offset);
    try std.testing.expectEqual(W1C, Enable.access);
}

test "snapshots extract fields and match field groups" {
    const Low = Field(u8, 0x03);
    const High = Field(bool, 0x80);
    const Reg = Register(u8, 0, .{ Low, High });
    var storage: u8 = 0x82;
    var register = Reg.init(&storage);
    const snapshot = register.captureState();

    storage = 0;
    try std.testing.expectEqual(@as(u8, 0x82), snapshot.raw());
    try std.testing.expectEqual(@as(u8, 2), snapshot.extract(Low));
    try std.testing.expect(snapshot.match(High.init(true)));
    try std.testing.expect(snapshot.matchAll(.{ Low.init(2), High.init(true) }));
    try std.testing.expect(snapshot.matchAny(.{ Low.init(1), High.init(true) }));
    try std.testing.expect(!snapshot.matchAny(.{ Low.init(1), High.init(false) }));
}

test "writes overwrite when nonvolatile bits have safe write policies" {
    const Clear = FieldWithAccess(bool, 0x01, W1C);
    const ReadWriteA = Field(bool, 0x02);
    const ReadWriteB = Field(bool, 0x04);
    const WriteOnly = FieldWithAccess(u8, 0xe0, WO);
    const Reg = Register(u8, 0x10, .{ Clear, ReadWriteA, ReadWriteB, WriteOnly });
    var storage: u8 = 0xff;
    var register = Reg.init(&storage);

    try std.testing.expectEqual(WriteKind.overwrite, register.write(.{
        ReadWriteA.init(false),
        ReadWriteB.init(true),
    }));
    try std.testing.expectEqual(@as(u8, 0x14), storage);
}

test "read modify write preserves volatile fields and clears safe-zero bits" {
    const Clear = FieldWithAccess(bool, 0x01, W1C);
    const ReadWrite = Field(bool, 0x02);
    const WriteOnly = FieldWithAccess(u8, 0xe0, WO);
    const Reg = Register(u8, 0x10, .{ Clear, ReadWrite, WriteOnly });
    var storage: u8 = 0xab;
    var register = Reg.init(&storage);

    try std.testing.expectEqual(WriteKind.read_modify_write, register.write(.{
        WriteOnly.init(3),
    }));
    try std.testing.expectEqual(@as(u8, 0xea), storage);
}