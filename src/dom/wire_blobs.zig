//! The Blobs of a serialized message as another process has them (GitHub #691,
//! docs/research/a-process-for-each-page.md): their bytes, beside the message.
//!
//! The data of a Blob that is a file of the disk is read as the message goes, for the other
//! process has no way to that file; one process reads it where its Blob is read.
//!
//! Chrome's messages have a handle to the browser process's blob storage instead
//! (storage/browser/blob/), Firefox's an IPCBlob, WebKit's a blob URL that the networking
//! process has an extension for (Source/WebCore/platform/network/BlobRegistry.h). Theirs do
//! not read a large file for nobody, which is worth having once pages send such.

const std = @import("std");
const Allocator = std.mem.Allocator;
const file = @import("file");
const runtime = @import("runtime");
const blob_bytes = @import("blob_bytes.zig");

/// How long a message may be, all of it, to go to another process: a quarter of what may wait
/// for a page's process that does not read (`ipc.Channel`), so that one message cuts none off.
pub const longest: usize = 128 << 20;

pub const WireBlob = struct {
    bytes: []const u8,
    mime_type: []const u8,

    /// The Blobs of `attachments`, the arena's. Null: they cannot go to another process - a file
    /// that cannot be read, more than `room` bytes, or what is no Blob.
    pub fn allOf(arena: Allocator, attachments: ?*const runtime.SerializedAttachments, room: u64) Allocator.Error!?[]const WireBlob {
        const attached: []const runtime.SerializedAttachments.Entry = if (attachments) |its| its.items.items else return &.{};
        var length: u64 = 0;
        // Asked before a byte is read.
        for (attached) |entry| {
            if (entry.tag != runtime.SerializedAttachments.blob_tag) return null;
            length +|= dataOf(entry).size();
        }
        if (length > room) return null;
        const blobs = try arena.alloc(WireBlob, attached.len);
        for (blobs, attached) |*blob, entry| {
            const data = dataOf(entry);
            const bytes = data.materialize(arena) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.NotFoundError, error.NotReadableError => return null,
            };
            blob.* = .{ .bytes = bytes, .mime_type = data.mime_type };
        }
        return blobs;
    }

    fn dataOf(entry: runtime.SerializedAttachments.Entry) *const file.BlobData {
        return @ptrCast(@alignCast(entry.ptr));
    }

    /// `blobs` beside a message of this process (copied): OWNED. Null for none.
    pub fn attach(blobs: []const WireBlob, allocator: Allocator) Allocator.Error!?*runtime.SerializedAttachments {
        if (blobs.len == 0) return null;
        const attachments: *runtime.SerializedAttachments = try .create(allocator);
        errdefer attachments.release();
        for (blobs) |blob| try blob_bytes.attach(attachments, blob.bytes, blob.mime_type);
        return attachments;
    }
};
