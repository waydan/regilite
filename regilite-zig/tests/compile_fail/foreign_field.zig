const regilite = @import("regilite");
const case = @import("case");

const Operation = @import("case").Operation;
const Factory = if (case.partition) regilite.PartitionRegister else regilite.Register;
const ForeignFactory = if (case.foreign_partition) regilite.PartitionRegister else regilite.Register;
const Layout = packed struct(u8) {
    value: u2,
    reserved: u6,
};
const options = .{ .access = .{ .reserved = regilite.Reserved } };
const ForeignLayout = if (case.partition != case.foreign_partition) Layout else packed struct(u8) {
    value: u2,
    reserved: u6,
};
const Reg = Factory(Layout, options);
const Foreign = ForeignFactory(ForeignLayout, options);

export fn misuse() void {
    var storage: u8 = 0;
    var register = Reg.init(&storage);
    switch (case.operation) {
        .snapshot_assignment => {
            const invalid: Reg.Snapshot = Foreign.init(&storage).captureState();
            _ = invalid;
        },
        .register_assignment => {
            const invalid: Reg = Foreign.init(&storage);
            _ = invalid;
        },
    }
    _ = register.write(.{ .value = 1 });
}
