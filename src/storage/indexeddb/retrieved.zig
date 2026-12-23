//! What an IndexedDB request retrieved (ED 6.2, 6.3), as the database has it. Its
//! request keeps this until script reads the result, for the getter that reads
//! first makes the value, in that getter's realm (GitHub #279).
const std = @import("std");
const Key = @import("key.zig").IDBKey;
const RecordSnapshot = @import("record_snapshot.zig").RecordSnapshot;

pub const Retrieved = union(enum) {
    key: Key,
    /// StructuredSerializeForStorage's output.
    value: []u8,
    record: RecordSnapshot,
    list: []Retrieved,

    /// `allocator`: of the value's bytes and of the list.
    pub fn deinit(self: *Retrieved, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .key => |*key| key.deinit(),
            .value => |bytes| allocator.free(bytes),
            .record => |*record| record.deinit(),
            .list => |items| {
                for (items) |*item| item.deinit(allocator);
                allocator.free(items);
            },
        }
    }
};
