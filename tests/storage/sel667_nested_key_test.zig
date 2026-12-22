//! A stored key of more arrays in one another than a key can have (GitHub #835). A database file is read back from disk, so
//! its bytes can claim any depth; the readers called themselves for each array, and a claim of about 30,000 ended the process.

const std = @import("std");
const storage = @import("storage");
const Reader = storage.indexeddb.backing_store.Reader;

const testing = std.testing;

/// How many arrays a key can nest (Blink's IndexedDBKey::kMaximumDepth, WebKit's maximumDepth).
const max_nesting = 2000;

/// `count` arrays in one another, the innermost empty, as the record store writes a key.
fn recordKey(count: usize) ![]u8 {
    const bytes = try testing.allocator.alloc(u8, 2 * count);
    @memset(bytes[0..count], 0x50);
    @memset(bytes[count..], 0x00);
    return bytes;
}

/// The same key as `encodeKey` writes it: a tag, the number of elements, and each element after its length.
fn columnKey(count: usize) ![]u8 {
    const bytes = try testing.allocator.alloc(u8, 9 * count - 4);
    var at: usize = 0;
    for (0..count) |level| {
        bytes[at] = 5;
        const last = level + 1 == count;
        std.mem.writeInt(u32, bytes[at + 1 ..][0..4], @intFromBool(!last), .big);
        at += 5;
        if (last) break;
        std.mem.writeInt(u32, bytes[at..][0..4], @intCast(bytes.len - at - 4), .big);
        at += 4;
    }
    return bytes;
}

test "a stored key as deep as a key can be is read whole, copied, compared and written again" {
    const bytes = try recordKey(max_nesting);
    defer testing.allocator.free(bytes);
    var reader: Reader = .{ .bytes = bytes };
    var key = try reader.key(testing.allocator);
    defer key.deinit();
    try testing.expect(reader.done());
    var copy = try key.clone(testing.allocator);
    defer copy.deinit();
    try testing.expectEqual(@as(i16, 0), storage.indexeddb.compareKeys(key, copy));
    var written: std.ArrayListUnmanaged(u8) = .empty;
    defer written.deinit(testing.allocator);
    try storage.indexeddb.backing_store.appendKey(&written, testing.allocator, copy);
    try testing.expectEqualSlices(u8, bytes, written.items);
    var skipping: Reader = .{ .bytes = bytes };
    try skipping.skipKey();
    try testing.expect(skipping.done());
}

test "a stored key deeper than a key can be is corrupt, and is not skipped either" {
    for ([_]usize{ max_nesting + 1, 262_144 }) |count| {
        errdefer std.debug.print("{d} arrays\n", .{count});
        const bytes = try recordKey(count);
        defer testing.allocator.free(bytes);
        var reader: Reader = .{ .bytes = bytes };
        if (reader.key(testing.allocator)) |read| {
            var key = read;
            key.deinit();
            return error.TestUnexpectedResult;
        } else |err| try testing.expectEqual(error.Corrupt, err);
        var skipping: Reader = .{ .bytes = bytes };
        try testing.expectError(error.Corrupt, skipping.skipKey());
    }
}

test "an end with no array before it, and an array with no end, are corrupt" {
    for ([_][]const u8{ &.{0x00}, &.{ 0x50, 0x50, 0x00 }, &.{0x50}, &.{} }) |bytes| {
        var reader: Reader = .{ .bytes = bytes };
        try testing.expectError(error.Corrupt, reader.key(testing.allocator));
        var skipping: Reader = .{ .bytes = bytes };
        try testing.expectError(error.Corrupt, skipping.skipKey());
    }
}

test "a skipped key ends where the read one does, whatever is in its arrays" {
    var bytes: std.ArrayListUnmanaged(u8) = .empty;
    defer bytes.deinit(testing.allocator);
    const Key = storage.indexeddb.IDBKey;
    const inner = [_]Key{ Key.string("a\x00b"), Key.array(&.{}), Key.number(1) };
    const outer = [_]Key{ Key.array(&inner), Key.date(2), Key.array(&inner), Key.binary("\x00\x01") };
    try storage.indexeddb.backing_store.appendKey(&bytes, testing.allocator, Key.array(&outer));
    const end = bytes.items.len;
    try storage.indexeddb.backing_store.appendKey(&bytes, testing.allocator, Key.number(3));
    var reader: Reader = .{ .bytes = bytes.items };
    var key = try reader.key(testing.allocator);
    defer key.deinit();
    try testing.expectEqual(end, reader.at);
    var skipping: Reader = .{ .bytes = bytes.items };
    try skipping.skipKey();
    try testing.expectEqual(end, skipping.at);
}

test "decodeKey: a key as deep as one can be comes back; a deeper one is no key, and nothing it held is left" {
    {
        const bytes = try columnKey(max_nesting);
        defer testing.allocator.free(bytes);
        var key = try storage.indexeddb.decodeKey(testing.allocator, bytes);
        defer key.deinit();
        const written = try storage.indexeddb.encodeKey(testing.allocator, key);
        defer testing.allocator.free(written);
        try testing.expectEqualSlices(u8, bytes, written);
    }
    for ([_]usize{ max_nesting + 1, 262_144 }) |count| {
        errdefer std.debug.print("{d} arrays\n", .{count});
        const bytes = try columnKey(count);
        defer testing.allocator.free(bytes);
        if (storage.indexeddb.decodeKey(testing.allocator, bytes)) |read| {
            var key = read;
            key.deinit();
            return error.TestUnexpectedResult;
        } else |err| try testing.expectEqual(error.InvalidKey, err);
    }
}

test "decodeKey: an array whose last element is cut off is no key, and the ones before it are freed" {
    const Key = storage.indexeddb.IDBKey;
    const elements = [_]Key{ Key.string("first"), Key.string("second") };
    const bytes = try storage.indexeddb.encodeKey(testing.allocator, Key.array(&elements));
    defer testing.allocator.free(bytes);
    try testing.expectError(error.InvalidKey, storage.indexeddb.decodeKey(testing.allocator, bytes[0 .. bytes.len - 1]));
}
