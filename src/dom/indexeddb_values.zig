//! A record's value as an object store keeps it (IndexedDB 3.0 6.1 "store a record into an object store"; GitHub #870): the bytes
//! that put(), add() or a cursor's update() serialized when it was called ("clone a value", 5.11), and in front of them what was not
//! known then:
//!
//! - the key that the store's generator gave the record, and the key path where step 1.1.3 injects it;
//! - the bytes of each of the value's files (a File that a page's user chose from the disk), which the serialization names by its
//!   place among them (runtime.SerializedAttachments) and does not read.
//!
//! Both go into the value where the value is read. Step 4, "! StructuredSerializeForStorage(value)", of a value that is those bytes
//! made into objects gives the same bytes again, and in the specification it cannot fail. In an engine it can: V8 takes the arrays
//! its own deserializer made for sparse ones, with more of the stack for each, so a value that put() took could fail when it was stored.
//!
//! Every engine keeps the bytes of the call, with the value's files beside them (Blink's IDBValue with its WebBlobInfo; WebKit's
//! IDBValue, blobFilePaths; Gecko's StructuredCloneFileParent). Blink and WebKit give the generated key to the value where it is read
//! (bindings/modules/v8/v8_binding_for_modules.cc DeserializeIDBValue; WebCore/bindings/js/IDBBindingUtilities.cpp
//! injectIDBKeyIntoScriptValue); Gecko leaves room for it in the bytes and writes it there (dom/indexedDB/IDBObjectStore.cpp,
//! StructuredCloneWriteInfo::mOffsetToKeyProp), which is for an engine whose serializer is its own.

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const file = @import("file");
const blob_bytes = @import("blob_bytes.zig");
const indexeddb_keys = @import("indexeddb_keys.zig");

/// The key a store's generator gave a record, and the store's key path.
pub const Generated = struct { number: f64, path: []const u8 };

/// What a part in front of the bytes begins with. The bytes' own first is neither: V8's is the tag of its version, 0xFF.
const key_part: u8 = 1;
const file_part: u8 = 2;

/// `bytes`, which a call serialized, with `generated` and `files` in front. OWNED. Null: there is neither, and `bytes` are the value.
///
/// A file that cannot be read fails the request with "UnknownError": the spec has no step for it (its "!" says the serialization
/// cannot fail), and its error table gives UnknownError to an operation that "failed for transient reasons unrelated to the database
/// itself or not covered by any other error". Firefox and Safari fail the put request with UnknownError and the transaction aborts
/// with it (probe, lane blobsrc2, chat.local 2026-11-29 2:33 PM UTC: Firefox 159.0.1, Safari 27.2; Gecko
/// ObjectStoreAddOrPutRequestOp::DoDatabaseWork maps a failed CreateFileFromStream to NS_ERROR_DOM_INDEXEDDB_UNKNOWN_ERR,
/// dom/indexedDB/ActorsParent.cpp at firefox 46b47ff24a; WebKit IDBTransaction::putOrAddOnServer, "Error preparing Blob/File data to be
/// stored in object store", Source/WebCore/Modules/indexeddb/IDBTransaction.cpp at 7b383b2a63). Chrome 157 lets the request succeed
/// and aborts the transaction at commit with DataError (Transaction::BlobWriteComplete,
/// content/browser/indexed_db/instance/transaction.cc at chromium 1fa7bf144c). Crane follows the Firefox + Safari majority (ruling
/// blobsrc2-3). A file changed since its selection is stored as it now is, with no error (dom.blob_bytes.readModeFor(.indexeddb_store),
/// the user's ruling blobsrc2-9: the Firefox + Safari majority).
pub fn withParts(allocator: std.mem.Allocator, generated: ?Generated, files: ?*const runtime.SerializedAttachments, bytes: []const u8) error{ OutOfMemory, DataCloneError, UnknownError }!?[]u8 {
    const attached = if (files) |list| list.items.items else &.{};
    if (generated == null and attached.len == 0) return null;
    var record: runtime.SerializationRecord = .init(allocator, true);
    defer record.deinit();
    if (generated) |key| {
        try record.bytes.append(allocator, key_part);
        try record.writeDouble(key.number);
        try record.writeString(key.path);
    }
    for (attached) |entry| {
        // Only a file-backed Blob's data is attached today (Blob's serialization steps).
        if (entry.tag != runtime.SerializedAttachments.blob_tag) return error.DataCloneError;
        const data: *const file.BlobData = @ptrCast(@alignCast(entry.ptr));
        const contents = data.readAll(allocator, blob_bytes.readModeFor(.indexeddb_store)) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.NotFoundError, error.NotReadableError => error.UnknownError,
        };
        defer allocator.free(contents);
        try record.bytes.append(allocator, file_part);
        try record.writeString(data.getType());
        try record.writeBytes(contents);
    }
    try record.bytes.appendSlice(allocator, bytes);
    return try record.bytes.toOwnedSlice(allocator);
}

/// What is in front of a value's bytes, and the bytes.
const Parts = struct {
    generated: ?Generated = null,
    /// One reference, the caller's.
    files: ?*runtime.SerializedAttachments = null,
    bytes: []const u8 = &.{},

    fn of(allocator: std.mem.Allocator, stored: []const u8) error{ OutOfMemory, DataCloneError }!Parts {
        var record: runtime.DeserializationRecord = .{ .bytes = stored };
        var parts: Parts = .{};
        errdefer if (parts.files) |files| files.release();
        while (true) {
            const rest = record.remaining();
            switch (if (rest.len == 0) 0 else rest[0]) {
                key_part => {
                    record.position += 1;
                    parts.generated = .{ .number = try record.readDouble(), .path = try record.readString() };
                },
                file_part => {
                    record.position += 1;
                    const kind = try record.readString();
                    const contents = try record.readBytes();
                    const files = parts.files orelse made: {
                        parts.files = try runtime.SerializedAttachments.create(allocator);
                        break :made parts.files.?;
                    };
                    const data = try file.BlobData.initWithType(allocator, contents, kind);
                    errdefer data.deinit();
                    _ = try files.append(runtime.SerializedAttachments.blob_tag, data, &releaseFile);
                },
                else => {
                    parts.bytes = rest;
                    return parts;
                },
            }
        }
    }
};

fn releaseFile(ptr: *anyopaque) void {
    const data: *file.BlobData = @ptrCast(@alignCast(ptr));
    data.deinit();
}

/// The value that `stored` is, made in `realm`: every reader of a record comes here. OWNED.
pub fn read(realm: runtime.Context, stored: []const u8) engine.Error!engine.Owned {
    const parts: Parts = try .of(realm.allocator, stored);
    defer if (parts.files) |files| files.release();
    const value = try engine.structuredDeserializeWithOptions(realm, parts.bytes, .{ .attachments = parts.files });
    errdefer value.release();
    if (parts.generated) |key| try indexeddb_keys.inject(realm, value.value, .number(key.number), key.path);
    return value;
}

test "a value with nothing in front is its bytes" {
    const bytes = [_]u8{ 0xFF, 0x0F, 'o', '{', 0 };
    try std.testing.expectEqual(null, try withParts(std.testing.allocator, null, null, &bytes));
    const parts: Parts = try .of(std.testing.allocator, &bytes);
    try std.testing.expectEqual(null, parts.generated);
    try std.testing.expectEqual(null, parts.files);
    try std.testing.expectEqualSlices(u8, &bytes, parts.bytes);
}

test "a generated key and a value's files are read back from in front of its bytes" {
    const allocator = std.testing.allocator;
    const bytes = [_]u8{ 0xFF, 0x0F, 'o', '{', 0 };
    const files = try runtime.SerializedAttachments.create(allocator);
    defer files.release();
    for ([_][]const u8{ "one", "" }) |contents| {
        const data = try file.BlobData.initWithType(allocator, contents, "text/x");
        errdefer data.deinit();
        _ = try files.append(runtime.SerializedAttachments.blob_tag, data, &releaseFile);
    }
    for ([_]?Generated{ null, .{ .number = 9007199254740992, .path = "a.b" }, .{ .number = 1, .path = "" } }) |generated| {
        const stored = (try withParts(allocator, generated, files, &bytes)).?;
        defer allocator.free(stored);
        const parts: Parts = try .of(allocator, stored);
        defer parts.files.?.release();
        try std.testing.expectEqualSlices(u8, &bytes, parts.bytes);
        if (generated) |key| {
            try std.testing.expectEqual(key.number, parts.generated.?.number);
            try std.testing.expectEqualStrings(key.path, parts.generated.?.path);
        } else try std.testing.expectEqual(null, parts.generated);
        for ([_][]const u8{ "one", "" }, 0..) |contents, i| {
            const data: *const file.BlobData = @ptrCast(@alignCast(parts.files.?.get(@intCast(i), runtime.SerializedAttachments.blob_tag).?));
            try std.testing.expectEqualStrings(contents, data.storage.memory.bytes);
            try std.testing.expectEqualStrings("text/x", data.getType());
        }
        // A record that ends inside a part is not one of ours.
        for (1..stored.len - bytes.len) |length| if (Parts.of(allocator, stored[0..length])) |cut| {
            if (cut.files) |list| list.release();
            try std.testing.expectEqual(0, cut.bytes.len);
        } else |err| try std.testing.expectEqual(error.DataCloneError, err);
    }
}
