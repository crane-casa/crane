//! The streams that a command hands a client to read (CDP IO.read, IO.close; GitHub
//! #1001): Chrome's DevToolsIOContext, one of each target
//! (content/browser/devtools/devtools_io_context.cc, devtools_stream_file.cc; BSD-3,
//! reproduced, not copied). A page's command makes one on its Browser's thread, and the
//! devtools thread reads it, as Chrome's browser process does: a page that is at work
//! holds no read up. The bytes are held in memory, where Chrome has a temporary file.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The streams of one Browser's tabs. Any thread.
pub const Streams = struct {
    lock: std.Io.Mutex = .init,
    list: std.ArrayListUnmanaged(Stream) = .empty,
    /// The handles are numbers, from 1, or behind the one that a list is made with.
    last: u64 = 0,

    const Stream = struct {
        handle: u64,
        /// The tab whose sessions may read it, or the one session that may (tracing.ownerOf).
        tab: u64,
        /// OWNED.
        bytes: []u8,
        at: usize = 0,
        /// Not text: it is read in base64.
        binary: bool,
    };

    pub fn deinit(self: *Streams, allocator: Allocator) void {
        for (self.list.items) |stream| allocator.free(stream.bytes);
        self.list.deinit(allocator);
    }

    /// A stream of `bytes`, taken here, for `tab`'s sessions: its handle.
    pub fn add(self: *Streams, allocator: Allocator, tab: u64, bytes: []u8) Allocator.Error!u64 {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        errdefer allocator.free(bytes);
        try self.list.append(allocator, .{ .handle = self.last + 1, .tab = tab, .bytes = bytes, .binary = !std.unicode.utf8ValidateSlice(bytes) });
        self.last += 1;
        return self.last;
    }

    pub const Chunk = struct { data: []const u8, base64: bool, eof: bool };

    /// At most `size` bytes of the stream from `offset`, or from where the last read
    /// ended, in `arena`; null when `tab` has no such stream. The read after the last
    /// byte says that it is the end. A read of a text ends at a character; bytes that are
    /// no text by themselves - fewer than a character has - are in base64, as a binary
    /// stream's are.
    pub fn read(self: *Streams, arena: Allocator, tab: u64, handle: []const u8, offset: ?u64, size: u64) Allocator.Error!?Chunk {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        const stream = &self.list.items[self.find(tab, handle) orelse return null];
        const from: usize = @intCast(@min(offset orelse stream.at, stream.bytes.len));
        if (from == stream.bytes.len) return .{ .data = "", .base64 = stream.binary, .eof = true };
        const rest = stream.bytes[from..];
        const bytes = rest[0..@intCast(@min(size, rest.len))];
        const text = if (stream.binary) "" else wholeCharacters(bytes);
        if (text.len != 0 and std.unicode.utf8ValidateSlice(text)) {
            stream.at = from + text.len;
            return .{ .data = try arena.dupe(u8, text), .base64 = false, .eof = false };
        }
        stream.at = from + bytes.len;
        const encoder = std.base64.standard.Encoder;
        return .{ .data = encoder.encode(try arena.alloc(u8, encoder.calcSize(bytes.len)), bytes), .base64 = true, .eof = false };
    }

    /// Whether `tab` has the stream.
    pub fn has(self: *Streams, tab: u64, handle: []const u8) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        return self.find(tab, handle) != null;
    }

    /// Whether `tab` had the stream, which is gone now.
    pub fn close(self: *Streams, allocator: Allocator, tab: u64, handle: []const u8) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        allocator.free(self.list.swapRemove(self.find(tab, handle) orelse return false).bytes);
        return true;
    }

    /// `tab` has closed: nobody reads its streams any more.
    pub fn closeAllOf(self: *Streams, allocator: Allocator, tab: u64) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        var i: usize = self.list.items.len;
        while (i != 0) {
            i -= 1;
            if (self.list.items[i].tab == tab) allocator.free(self.list.swapRemove(i).bytes);
        }
    }

    fn find(self: *const Streams, tab: u64, handle: []const u8) ?usize {
        const number = std.fmt.parseInt(u64, handle, 10) catch return null;
        for (self.list.items, 0..) |stream, i| if (stream.handle == number and stream.tab == tab) return i;
        return null;
    }

    /// `text` without the character that it ends in the middle of
    /// (base::TruncateUTF8ToByteSize).
    fn wholeCharacters(text: []const u8) []const u8 {
        var start = text.len;
        while (start != 0) {
            start -= 1;
            if (text[start] & 0xc0 != 0x80) break;
        } else return text;
        const length = std.unicode.utf8ByteSequenceLength(text[start]) catch return text;
        return if (start + length > text.len) text[0..start] else text;
    }
};

const testing = std.testing;

fn expectChunk(expected: ?Streams.Chunk, streams: *Streams, tab: u64, handle: []const u8, offset: ?u64, size: u64) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const chunk = try streams.read(arena.allocator(), tab, handle, offset, size);
    const wanted = expected orelse return testing.expectEqual(null, chunk);
    try testing.expectEqualStrings(wanted.data, chunk.?.data);
    try testing.expectEqual(wanted.base64, chunk.?.base64);
    try testing.expectEqual(wanted.eof, chunk.?.eof);
}

test "a stream is read on from where the last read ended, or from where a client says" {
    var streams: Streams = .{};
    defer streams.deinit(testing.allocator);
    try testing.expectEqual(1, try streams.add(testing.allocator, 7, try testing.allocator.dupe(u8, "text")));
    try expectChunk(.{ .data = "text", .base64 = false, .eof = false }, &streams, 7, "1", null, 100);
    try expectChunk(.{ .data = "", .base64 = false, .eof = true }, &streams, 7, "1", null, 100);
    try expectChunk(.{ .data = "te", .base64 = false, .eof = false }, &streams, 7, "1", 0, 2);
    try expectChunk(.{ .data = "xt", .base64 = false, .eof = false }, &streams, 7, "1", null, 100);
    try expectChunk(.{ .data = "", .base64 = false, .eof = true }, &streams, 7, "1", 9, 100);
    // Another tab's, one that is not, and one that was closed.
    try expectChunk(null, &streams, 8, "1", null, 100);
    try expectChunk(null, &streams, 7, "2", null, 100);
    try expectChunk(null, &streams, 7, "one", null, 100);
    try testing.expect(!streams.close(testing.allocator, 8, "1"));
    try testing.expect(streams.close(testing.allocator, 7, "1"));
    try testing.expect(!streams.close(testing.allocator, 7, "1"));
    try expectChunk(null, &streams, 7, "1", null, 100);
}

test "a read of a text ends at a character, and what is no text is in base64" {
    var streams: Streams = .{};
    defer streams.deinit(testing.allocator);
    _ = try streams.add(testing.allocator, 1, try testing.allocator.dupe(u8, "aéaéaéaé"));
    try expectChunk(.{ .data = "aéaéa", .base64 = false, .eof = false }, &streams, 1, "1", null, 8);
    try expectChunk(.{ .data = "éaé", .base64 = false, .eof = false }, &streams, 1, "1", null, 6);
    // Less than a character, and from the middle of one.
    try expectChunk(.{ .data = "ww==", .base64 = true, .eof = false }, &streams, 1, "1", 1, 1);
    try expectChunk(.{ .data = "qWE=", .base64 = true, .eof = false }, &streams, 1, "1", null, 2);
    _ = try streams.add(testing.allocator, 1, try testing.allocator.dupe(u8, &.{ 0, 255, 254, 1 }));
    try expectChunk(.{ .data = "AP/+AQ==", .base64 = true, .eof = false }, &streams, 1, "2", null, 100);
    try expectChunk(.{ .data = "", .base64 = true, .eof = true }, &streams, 1, "2", null, 100);
    streams.closeAllOf(testing.allocator, 1);
    try expectChunk(null, &streams, 1, "2", null, 100);
}
