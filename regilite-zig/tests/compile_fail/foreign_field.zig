const regilite = @import("regilite");
const case = @import("case");

const Identity = struct {};
const ForeignIdentity = if (case.partition != case.foreign_partition) Identity else struct {};
const Factory = if (case.partition) regilite.PartitionRegister else regilite.Register;
const ForeignFactory = if (case.foreign_partition) regilite.PartitionRegister else regilite.Register;
const schema = .{ .reset = 0, .fields = .{
    .low = .{ .value_type = u2, .offset = 0, .access = regilite.RW },
    .high = .{ .value_type = u2, .offset = 4, .access = regilite.RW },
} };
const Reg = Factory(Identity, u8, schema);
const Foreign = ForeignFactory(ForeignIdentity, u8, schema);

export fn misuse() void {
    var storage: u8 = 0;
    var register = Reg.init(&storage);
    const snapshot = register.captureState();
    const Field = Foreign.Field(.low);
    const foreign = Field.init(1);
    const mixed = .{ Reg.Field(.high).init(2), foreign };

    switch (case.operation) {
        .write => _ = register.write(.{foreign}),
        .mixed_write => _ = register.write(mixed),
        .extract => _ = register.extract(Field),
        .match => _ = register.match(foreign),
        .match_all => _ = register.matchAll(mixed),
        .match_any => _ = register.matchAny(mixed),
        .snapshot_extract => _ = snapshot.extract(Field),
        .snapshot_match => _ = snapshot.match(foreign),
        .snapshot_match_all => _ = snapshot.matchAll(mixed),
        .snapshot_match_any => _ = snapshot.matchAny(mixed),
        .snapshot_assignment => {
            const invalid: Reg.Snapshot = Foreign.init(&storage).captureState();
            _ = invalid;
        },
        .register_assignment => {
            const invalid: Reg = Foreign.init(&storage);
            _ = invalid;
        },
        .field_assignment => {
            const invalid: Reg.Field(.low) = foreign;
            _ = invalid;
        },
    }
}
