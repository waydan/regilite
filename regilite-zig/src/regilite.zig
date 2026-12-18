const std = @import("std");

pub const BitState = enum {
    zero,
    reset,
    volatile_bits,
};

pub fn AccessType(
    comptime always_reads: BitState,
    comptime safe_write: BitState,
    comptime readable: bool,
    comptime writable: bool,
    comptime reserved: bool,
) type {
    return struct {
        pub const read_state = always_reads;
        pub const write_state = safe_write;
        pub const can_read = readable;
        pub const can_write = writable;
        pub const is_reserved = reserved;
    };
}

pub const WO = AccessType(.reset, .zero, false, true, false);
pub const RO = AccessType(.volatile_bits, .volatile_bits, true, false, false);
pub const W1C = AccessType(.volatile_bits, .zero, true, true, false);
pub const RW = AccessType(.volatile_bits, .volatile_bits, true, true, false);
pub const Reserved = AccessType(.reset, .reset, false, false, true);

fn storageType(comptime Layout: type) type {
    const info = @typeInfo(Layout);
    if (info != .@"struct") @compileError("register layout must be a packed struct");
    const layout = info.@"struct";
    if (layout.layout != .@"packed") @compileError("register layout must be a packed struct");
    if (layout.backing_integer) |UInt| return UInt;
    @compileError("register layout must declare an unsigned backing integer");
}

fn validateStorage(comptime UInt: type) void {
    const info = @typeInfo(UInt);
    if (info != .int or info.int.signedness != .unsigned or
        (info.int.bits != 8 and info.int.bits != 16 and info.int.bits != 32 and info.int.bits != 64))
    {
        @compileError("register storage must be u8, u16, u32, or u64");
    }
}

fn validateKeys(comptime value: anytype, comptime allowed: []const []const u8, comptime message: []const u8) void {
    const info = @typeInfo(@TypeOf(value));
    if (info != .@"struct" or (info.@"struct".is_tuple and info.@"struct".field_names.len != 0)) {
        @compileError(message);
    }
    for (info.@"struct".field_names) |name| {
        var recognized = false;
        for (allowed) |key| {
            if (std.mem.eql(u8, name, key)) recognized = true;
        }
        if (!recognized) @compileError("unknown register declaration option: " ++ name);
    }
}

fn validateNamedStruct(comptime value: anytype, comptime message: []const u8) void {
    const info = @typeInfo(@TypeOf(value));
    if (info != .@"struct" or (info.@"struct".is_tuple and info.@"struct".field_names.len != 0)) {
        @compileError(message);
    }
}

fn fieldNames(comptime Layout: type) []const [:0]const u8 {
    return @typeInfo(Layout).@"struct".field_names;
}

fn fieldIndex(comptime Layout: type, comptime name: []const u8) usize {
    @setEvalBranchQuota(100_000);
    for (fieldNames(Layout), 0..) |field_name, index| {
        if (std.mem.eql(u8, field_name, name)) return index;
    }
    @compileError("unknown register field: " ++ name);
}

fn fieldType(comptime Layout: type, comptime name: []const u8) type {
    return @typeInfo(Layout).@"struct".field_types[fieldIndex(Layout, name)];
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
        .@"enum" => @intCast(@backingInt(value)),
        else => unreachable,
    };
}

fn fromRaw(comptime Value: type, raw: RawValue(Value)) Value {
    if (Value == bool) return raw != 0;
    return switch (@typeInfo(Value)) {
        .int => @bitCast(raw),
        .@"enum" => @fromBackingInt(@intCast(raw)),
        else => unreachable,
    };
}

fn Access(comptime options: anytype, comptime name: []const u8) type {
    if (@hasField(@TypeOf(options), "access") and @hasField(@TypeOf(options.access), name)) {
        return @field(options.access, name);
    }
    return RW;
}

fn validateAccess(comptime Policy: type) void {
    if (!@hasDecl(Policy, "read_state") or !@hasDecl(Policy, "write_state") or
        !@hasDecl(Policy, "can_read") or !@hasDecl(Policy, "can_write") or
        !@hasDecl(Policy, "is_reserved") or @TypeOf(Policy.read_state) != BitState or
        @TypeOf(Policy.write_state) != BitState or @TypeOf(Policy.can_read) != bool or
        @TypeOf(Policy.can_write) != bool or @TypeOf(Policy.is_reserved) != bool)
    {
        @compileError("field access must provide BitState states and explicit capabilities");
    }
}

fn Descriptor(comptime UInt: type) type {
    return struct {
        value_type: type,
        access: type,
        offset: std.math.Log2Int(UInt),
        mask: UInt,
    };
}

fn descriptor(comptime Layout: type, comptime options: anytype, comptime index: usize) Descriptor(storageType(Layout)) {
    const UInt = storageType(Layout);
    const name = fieldNames(Layout)[index];
    const Value = fieldType(Layout, name);
    const width = valueWidth(Value);
    const offset = @bitOffsetOf(Layout, name);
    if (width > @bitSizeOf(UInt) or offset > @bitSizeOf(UInt) - width) {
        @compileError("register field extends beyond storage");
    }
    const Policy = Access(options, name);
    validateAccess(Policy);
    const raw_mask: RawValue(Value) = std.math.maxInt(RawValue(Value));
    const mask = @as(UInt, @intCast(raw_mask)) << @intCast(offset);
    return .{
        .value_type = Value,
        .access = Policy,
        .offset = @intCast(offset),
        .mask = mask,
    };
}

fn Descriptors(comptime Layout: type) type {
    const UInt = storageType(Layout);
    return [fieldNames(Layout).len]Descriptor(UInt);
}

fn normalizeFields(comptime Layout: type, comptime options: anytype) Descriptors(Layout) {
    @setEvalBranchQuota(10_000);
    var result: Descriptors(Layout) = undefined;
    for (fieldNames(Layout), 0..) |_, index| result[index] = descriptor(Layout, options, index);
    return result;
}

fn Masks(comptime UInt: type) type {
    return struct {
        reserved: UInt = 0,
        safe_zero: UInt = 0,
        safe_reset: UInt = 0,
        reads_zero: UInt = 0,
        reads_reset: UInt = 0,
    };
}

fn fieldMasks(comptime UInt: type, comptime layouts: []const Descriptor(UInt)) Masks(UInt) {
    var masks = Masks(UInt){};
    for (layouts) |field| {
        if (field.access.is_reserved) masks.reserved |= field.mask;
        if (field.access.write_state == .zero) masks.safe_zero |= field.mask;
        if (field.access.write_state == .reset) masks.safe_reset |= field.mask;
        if (field.access.read_state == .zero) masks.reads_zero |= field.mask;
        if (field.access.read_state == .reset) masks.reads_reset |= field.mask;
    }
    masks.safe_reset |= masks.reserved;
    masks.reads_reset |= masks.reserved;
    return masks;
}

fn updateMask(comptime Layout: type, comptime options: anytype, comptime Update: type) storageType(Layout) {
    const info = @typeInfo(Update);
    if (info != .@"struct" or (info.@"struct".is_tuple and info.@"struct".field_names.len != 0)) {
        @compileError("register updates must be named structs");
    }
    if (Update == Layout) @compileError("register updates must not be complete layout values");
    var mask: storageType(Layout) = 0;
    for (info.@"struct".field_names) |name| {
        const index = fieldIndex(Layout, name);
        const item = descriptor(Layout, options, index);
        if (!item.access.can_write or item.access.is_reserved) {
            @compileError("register field is not writable");
        }
        mask |= item.mask;
    }
    if (mask == 0) @compileError("register writes must not be empty");
    return mask;
}

fn groupMask(comptime Layout: type, comptime options: anytype, comptime Group: type) storageType(Layout) {
    const info = @typeInfo(Group);
    if (info != .@"struct" or (info.@"struct".is_tuple and info.@"struct".field_names.len != 0)) {
        @compileError("register field groups must be named structs");
    }
    var mask: storageType(Layout) = 0;
    for (info.@"struct".field_names) |name| {
        const index = fieldIndex(Layout, name);
        const item = descriptor(Layout, options, index);
        if (!item.access.can_read or item.access.is_reserved) {
            @compileError("register field is not readable");
        }
        mask |= item.mask;
    }
    return mask;
}

fn groupBits(comptime Layout: type, comptime options: anytype, values: anytype) storageType(Layout) {
    const UInt = storageType(Layout);
    var bits: UInt = 0;
    inline for (@typeInfo(@TypeOf(values)).@"struct".field_names) |name| {
        const item = descriptor(Layout, options, fieldIndex(Layout, name));
        const Value = item.value_type;
        const value: Value = @field(values, name);
        bits |= @as(UInt, @intCast(toRaw(Value, value))) << item.offset;
    }
    return bits;
}

fn matchesAll(comptime Layout: type, comptime options: anytype, raw: storageType(Layout), values: anytype) bool {
    const mask = comptime groupMask(Layout, options, @TypeOf(values));
    const bits = groupBits(Layout, options, values);
    return (raw & mask) == bits;
}

fn matchesField(
    comptime Layout: type,
    comptime options: anytype,
    raw: storageType(Layout),
    comptime name: []const u8,
    value: anytype,
) bool {
    const item = descriptor(Layout, options, fieldIndex(Layout, name));
    const Value = item.value_type;
    const expected: Value = value;
    const expected_raw = toRaw(Value, expected);
    const actual_raw: RawValue(Value) = @intCast((raw & item.mask) >> item.offset);
    return actual_raw == expected_raw;
}

fn partitionBytes(comptime UInt: type, comptime mask: UInt) comptime_int {
    if (mask == 0) @compileError("partition write requires at least one field");
    const first_byte = @ctz(mask) / 8;
    const last_byte = (@bitSizeOf(UInt) - 1 - @clz(mask)) / 8;
    var byte_count = 1;
    while (first_byte / byte_count != last_byte / byte_count) : (byte_count *= 2) {}
    return byte_count;
}

pub const WriteKind = enum {
    overwrite,
    read_modify_write,
};

fn WriteReceipt(comptime UInt: type) type {
    return struct {
        pub const value_type = UInt;
        stored_address: usize,

        pub fn address(self: @This()) usize {
            return self.stored_address;
        }
    };
}

pub fn Register(comptime Layout: type, comptime options: anytype) type {
    return RegisterImpl(Layout, options, false);
}

pub fn PartitionRegister(comptime Layout: type, comptime options: anytype) type {
    return RegisterImpl(Layout, options, true);
}

fn RegisterImpl(comptime Layout: type, comptime options: anytype, comptime partition: bool) type {
    const UInt = storageType(Layout);
    validateStorage(UInt);
    validateKeys(options, &.{ "reset", "access" }, "register options must be named structs");
    const layout_info = @typeInfo(Layout).@"struct";
    if (layout_info.field_names.len == 0) @compileError("register layout must have at least one field");
    if (@bitSizeOf(Layout) != @bitSizeOf(UInt)) @compileError("register layout must fill its backing integer");

    if (@hasField(@TypeOf(options), "access")) {
        validateNamedStruct(options.access, "register access policies must be named structs");
        for (@typeInfo(@TypeOf(options.access)).@"struct".field_names) |name| {
            _ = fieldIndex(Layout, name);
            if (@TypeOf(@field(options.access, name)) != type) {
                @compileError("field access must be a policy type");
            }
        }
    }
    const layouts = normalizeFields(Layout, options);
    const masks = fieldMasks(UInt, &layouts);
    const reset: UInt = if (@hasField(@TypeOf(options), "reset")) options.reset else 0;

    return struct {
        const Self = @This();

        pub const layout_type = Layout;
        pub const storage_type = UInt;

        pointer: *UInt,

        pub const Snapshot = struct {
            // Preserve the owner's type without increasing storage or alignment.
            owner: [0]*Self align(1) = .{},
            raw_state: UInt,

            pub fn raw(self: @This()) UInt {
                return self.raw_state;
            }

            pub fn extract(self: @This(), comptime name: anytype) fieldType(Layout, @tagName(name)) {
                const index = comptime fieldIndex(Layout, @tagName(name));
                const item = layouts[index];
                if (!item.access.can_read or item.access.is_reserved) {
                    @compileError("register field is not readable");
                }
                const Value = item.value_type;
                const raw_value: RawValue(Value) = @intCast((self.raw_state & item.mask) >> item.offset);
                return fromRaw(Value, raw_value);
            }

            pub fn matchAll(self: @This(), values: anytype) bool {
                return matchesAll(Layout, options, self.raw_state, values);
            }

            pub fn matchAny(self: @This(), values: anytype) bool {
                comptime _ = groupMask(Layout, options, @TypeOf(values));
                inline for (@typeInfo(@TypeOf(values)).@"struct".field_names) |name| {
                    const item = descriptor(Layout, options, fieldIndex(Layout, name));
                    if (!item.access.can_read or item.access.is_reserved) {
                        @compileError("register field is not readable");
                    }
                    if (matchesField(Layout, options, self.raw_state, name, @field(values, name))) return true;
                }
                return false;
            }
        };

        pub fn init(pointer: *volatile UInt) Self {
            return .{ .pointer = @ptrFromInt(@intFromPtr(pointer)) };
        }

        fn volatilePointer(self: *const Self) *volatile UInt {
            return @ptrFromInt(@intFromPtr(self.pointer));
        }

        pub fn rawRead(self: *const Self) UInt {
            return self.volatilePointer().*;
        }

        pub fn rawWrite(self: *Self, state: UInt) void {
            self.volatilePointer().* = state;
        }

        pub fn captureState(self: *const Self) Snapshot {
            return .{ .raw_state = self.volatilePointer().* };
        }

        pub fn extract(self: *const Self, comptime name: anytype) fieldType(Layout, @tagName(name)) {
            return self.captureState().extract(name);
        }

        pub fn matchAll(self: *const Self, values: anytype) bool {
            return self.captureState().matchAll(values);
        }

        pub fn matchAny(self: *const Self, values: anytype) bool {
            return self.captureState().matchAny(values);
        }

        fn WriteResult(comptime Update: type) type {
            const mask = updateMask(Layout, options, Update);
            return if (partition) WriteReceipt(@Int(.unsigned, partitionBytes(UInt, mask) * 8)) else WriteKind;
        }

        pub fn write(self: *Self, values: anytype) WriteResult(@TypeOf(values)) {
            const static_mask = comptime updateMask(Layout, options, @TypeOf(values));
            const bits = groupBits(Layout, options, values);
            if (partition) {
                const byte_count = comptime partitionBytes(UInt, static_mask);
                const block_offset = comptime (@ctz(static_mask) / 8 / byte_count) * byte_count;
                const shift: std.math.Log2Int(UInt) = block_offset * 8;
                const BlockUInt = @Int(.unsigned, byte_count * 8);
                const block_address = @intFromPtr(self.pointer) + block_offset;
                const block_pointer: *volatile BlockUInt = @ptrFromInt(block_address);
                const partition_mask: BlockUInt = @intCast(static_mask >> shift);
                const partition_bits: BlockUInt = @intCast(bits >> shift);
                const previous = block_pointer.*;
                block_pointer.* = (previous & ~partition_mask) | partition_bits;
                return .{ .stored_address = block_address };
            }

            const can_overwrite = (static_mask | masks.reserved | masks.safe_zero | masks.safe_reset) == std.math.maxInt(UInt);
            if (can_overwrite) {
                const reset_bits = reset & masks.safe_reset & ~static_mask;
                self.volatilePointer().* = bits | reset_bits;
                return .overwrite;
            }

            const keep_mask = ~(static_mask | masks.safe_zero) | masks.reads_zero |
                (masks.reads_reset & ~reset);
            const pointer = self.volatilePointer();
            const previous = pointer.*;
            pointer.* = (previous & keep_mask) | bits;
            return .read_modify_write;
        }
    };
}

test "named updates coalesce, preserve omitted fields, and support enum literals" {
    const Mode = enum(u2) { off = 0, on = 1, _ };
    const Layout = packed struct(u8) {
        enable: bool,
        mode: Mode,
        trim: i3,
        pending: bool,
        reserved: u1,
    };
    const Reg = Register(Layout, .{ .access = .{
        .pending = W1C,
        .reserved = Reserved,
    } });
    var storage: u8 = 0;
    var register = Reg.init(&storage);
    _ = register.write(.{ .enable = true, .mode = .on, .trim = -2 });
    try std.testing.expectEqual(@as(u8, 0x33), storage);
    try std.testing.expectEqual(WriteKind.read_modify_write, register.write(.{ .enable = false }));
    try std.testing.expectEqual(@as(u8, 0x32), storage);
    const snapshot = register.captureState();
    try std.testing.expectEqual(@as(i3, -2), snapshot.extract(.trim));
    try std.testing.expect(snapshot.matchAll(.{ .enable = false, .trim = -2 }));
    try std.testing.expect(snapshot.matchAny(.{ .mode = .on, .pending = true }));
    try std.testing.expect(snapshot.matchAll(.{}));
    try std.testing.expect(!snapshot.matchAny(.{}));
}

test "writes preserve reset and access policy behavior" {
    const Layout = packed struct(u8) {
        clear: bool,
        read_write: bool,
        reserved: u3,
        write_only: u3,
    };
    const Reg = Register(Layout, .{
        .reset = 0x10,
        .access = .{
            .clear = W1C,
            .reserved = Reserved,
            .write_only = WO,
        },
    });
    var storage: u8 = 0xab;
    var register = Reg.init(&storage);
    try std.testing.expectEqual(WriteKind.read_modify_write, register.write(.{ .write_only = 3 }));
    try std.testing.expectEqual(@as(u8, 0xea), storage);
}

test "read only, write only, and reserved capabilities are explicit" {
    const Layout = packed struct(u8) {
        readable: bool,
        read_only: bool,
        write_only: bool,
        reserved: u5,
    };
    const Reg = Register(Layout, .{ .access = .{
        .read_only = RO,
        .write_only = WO,
        .reserved = Reserved,
    } });
    var storage: u8 = 0b11;
    const register = Reg.init(&storage);
    try std.testing.expectEqual(true, register.extract(.read_only));
    try std.testing.expect(register.matchAll(.{ .read_only = true }));
}

test "named extraction and matching work on both register flavors" {
    inline for (.{ Register, PartitionRegister }) |Factory| {
        const Layout = packed struct(u8) {
            enable: bool,
            value: u3,
            reserved: u4,
        };
        const Reg = Factory(Layout, .{
            .access = .{ .reserved = Reserved },
        });
        var storage: u8 = 0;
        var register = Reg.init(&storage);
        _ = register.write(.{ .enable = true, .value = 5 });

        try std.testing.expectEqual(true, register.extract(.enable));
        try std.testing.expectEqual(@as(u3, 5), register.extract(.value));
        try std.testing.expect(register.matchAll(.{ .enable = true, .value = 5 }));
        try std.testing.expect(register.matchAny(.{ .enable = false, .value = 5 }));

        const snapshot = register.captureState();
        storage = 0;
        try std.testing.expectEqual(@as(u3, 5), snapshot.extract(.value));
        try std.testing.expect(snapshot.matchAll(.{ .enable = true }));
        try std.testing.expect(snapshot.matchAny(.{ .enable = true, .value = 0 }));
    }
}

test "partition writes select the smallest aligned access and preserve neighbors" {
    const Layout = packed struct(u32) {
        low: u8,
        nibble: u4,
        rest: u20,
    };
    const Reg = PartitionRegister(Layout, .{});
    var storage: u32 = 0xaabb_ccdd;
    var register = Reg.init(&storage);
    const receipt = register.write(.{ .nibble = 5 });
    try std.testing.expectEqual(u8, @TypeOf(receipt).value_type);
    try std.testing.expectEqual(@intFromPtr(&storage) + 1, receipt.address());
    try std.testing.expectEqual(@as(u32, 0xaabb_c5dd), storage);
}

test "signed, full-width, and high-bit fields use storage-width arithmetic" {
    inline for (.{ u8, u16, u32, u64 }) |UInt| {
        const Layout = packed struct(UInt) {
            value: UInt,
        };
        const Reg = Register(Layout, .{});
        var storage: UInt = 0;
        var register = Reg.init(&storage);
        _ = register.write(.{ .value = std.math.maxInt(UInt) });
        try std.testing.expectEqual(std.math.maxInt(UInt), storage);
        try std.testing.expectEqual(std.math.maxInt(UInt), register.extract(.value));
    }

    const SignedLayout = packed struct(u8) {
        low: u2,
        trim: i3,
        high: u3,
    };
    const SignedReg = Register(SignedLayout, .{});
    var storage: u8 = 0xa3;
    var register = SignedReg.init(&storage);
    _ = register.write(.{ .trim = -2 });
    try std.testing.expectEqual(@as(i3, -2), register.extract(.trim));
    try std.testing.expectEqual(@as(u8, 0xbb), storage);
}

test "bool, one-bit integers, and signed extrema round trip" {
    const OneBitLayout = packed struct(u8) {
        low: u7,
        high: u1,
    };
    const OneBitReg = Register(OneBitLayout, .{});
    var one_bit_storage: u8 = 0;
    var one_bit = OneBitReg.init(&one_bit_storage);
    _ = one_bit.write(.{ .high = 1 });
    try std.testing.expectEqual(@as(u8, 0x80), one_bit_storage);
    try std.testing.expectEqual(@as(u1, 1), one_bit.extract(.high));

    inline for (.{ i1, i8, i16, i32, i64 }) |Signed| {
        const UInt = @Int(.unsigned, @max(8, @bitSizeOf(Signed)));
        const Layout = if (Signed == i1)
            packed struct(u8) {
                signed: i1,
                reserved: u7,
            }
        else
            packed struct(UInt) {
                signed: Signed,
            };
        const Reg = Register(Layout, .{});
        var storage: UInt = 0;
        var register = Reg.init(&storage);
        inline for (.{ std.math.minInt(Signed), std.math.maxInt(Signed) }) |value| {
            _ = register.write(.{ .signed = value });
            try std.testing.expectEqual(value, register.extract(.signed));
            try std.testing.expectEqual(value, register.captureState().extract(.signed));
        }
    }
}

test "shared layouts share register types, snapshots, and functions" {
    const Layout = packed struct(u8) {
        low: u2,
        reserved: u6,
    };
    const options = .{ .access = .{ .reserved = Reserved } };
    const A = Register(Layout, options);
    const B = Register(Layout, options);
    const Shared = struct {
        fn configure(register: *A) void {
            _ = register.write(.{ .low = 2 });
        }

        fn value(snapshot: A.Snapshot) u2 {
            return snapshot.extract(.low);
        }
    };
    var a_storage: u8 = 0;
    var b_storage: u8 = 0;
    var a = A.init(&a_storage);
    var b = B.init(&b_storage);
    Shared.configure(&a);
    Shared.configure(&b);
    try std.testing.expectEqual(@as(u8, 2), a_storage);
    try std.testing.expectEqual(@as(u8, 2), b_storage);
    try std.testing.expect(A == B);
    try std.testing.expect(A.Snapshot == B.Snapshot);
    try std.testing.expectEqual(@as(u2, 2), Shared.value(b.captureState()));
    _ = b.write(.{ .low = 1 });
    try std.testing.expectEqual(@as(u8, 2), a_storage);
    try std.testing.expectEqual(@as(u8, 1), b_storage);
    try std.testing.expect(A != PartitionRegister(Layout, options));
    try std.testing.expect(A.Snapshot != PartitionRegister(Layout, options).Snapshot);
    try std.testing.expect(A != Register(Layout, .{ .reset = 1, .access = .{ .reserved = Reserved } }));
    try std.testing.expect(A.Snapshot != Register(Layout, .{ .reset = 1, .access = .{ .reserved = Reserved } }).Snapshot);
    const ReadOnly = Register(Layout, .{ .access = .{ .low = RO, .reserved = Reserved } });
    try std.testing.expect(A != ReadOnly);
    try std.testing.expect(A.Snapshot != ReadOnly.Snapshot);
    try std.testing.expectEqual(@sizeOf(u8), @sizeOf(A.Snapshot));
    try std.testing.expect(A.layout_type == Layout);
    try std.testing.expect(A.storage_type == u8);
}
