//! The streams that a command hands a client to read (CDP IO.read, IO.close; GitHub
//! #1001): Chrome's DevToolsIOContext, one of each target
//! (content/browser/devtools/devtools_io_context.cc, devtools_stream_file.cc; BSD-3,
//! reproduced, not copied). A page's command makes one on its Browser's thread, and the
//! devtools thread reads it, as Chrome's browser process does: a page that is at work
//! holds no read up. The bytes are held in memory, and those of a document that may be large, a PDF, in a file that
//! has no name (`File`), where Chrome has a temporary file for all of them.

const std = @import("std");
const platform = @import("platform");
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
        bytes: []u8 = &.{},
        /// In the place of `bytes`. OWNED.
        file: ?File = null,
        at: usize = 0,
        /// Not text: it is read in base64.
        binary: bool,

        fn end(self: *const Stream, allocator: Allocator) void {
            if (self.file) |file| platform.closeFile(file.writer) catch {};
            allocator.free(self.bytes);
        }
    };

    /// One of platform.createUnnamedFile's, with so many bytes.
    pub const File = struct { writer: platform.OpenFile, len: u64 };

    pub fn deinit(self: *Streams, allocator: Allocator) void {
        for (self.list.items) |*stream| stream.end(allocator);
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

    /// The same of a file with no text, which is taken here.
    pub fn addFile(self: *Streams, allocator: Allocator, tab: u64, file: File) Allocator.Error!u64 {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        const stream: Stream = .{ .handle = self.last + 1, .tab = tab, .file = file, .binary = true };
        errdefer stream.end(allocator);
        try self.list.append(allocator, stream);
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
        if (stream.file) |file| {
            const begins: u64 = @min(offset orelse stream.at, file.len);
            if (begins == file.len) return .{ .data = "", .base64 = true, .eof = true };
            const room = try arena.alloc(u8, @intCast(@min(size, file.len - begins)));
            // (A disk that has lost it has no more of it: the stream ends there.)
            const own = room[0 .. platform.readFileAt(file.writer, begins, room) catch 0];
            stream.at = @intCast(begins + own.len);
            const encoder = std.base64.standard.Encoder;
            return .{ .data = encoder.encode(try arena.alloc(u8, encoder.calcSize(own.len)), own), .base64 = true, .eof = own.len == 0 };
        }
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
        const gone = self.list.swapRemove(self.find(tab, handle) orelse return false);
        gone.end(allocator);
        return true;
    }

    /// `tab` has closed: nobody reads its streams any more.
    pub fn closeAllOf(self: *Streams, allocator: Allocator, tab: u64) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        var i: usize = self.list.items.len;
        while (i != 0) {
            i -= 1;
            if (self.list.items[i].tab != tab) continue;
            const gone = self.list.swapRemove(i);
            gone.end(allocator);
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

test "a stream of a file is read in pieces, from where the last one ended or from anywhere, and the file goes with it" {
    var streams: Streams = .{};
    defer streams.deinit(testing.allocator);
    const file = try platform.createUnnamedFile();
    try platform.appendToFile(file, .from("%PDF-1.7"));
    try testing.expectEqual(1, try streams.addFile(testing.allocator, 7, .{ .writer = file, .len = 8 }));
    try expectChunk(.{ .data = "JVBE", .base64 = true, .eof = false }, &streams, 7, "1", null, 3);
    try expectChunk(.{ .data = "Ri0xLjc=", .base64 = true, .eof = false }, &streams, 7, "1", null, 100);
    try expectChunk(.{ .data = "", .base64 = true, .eof = true }, &streams, 7, "1", null, 100);
    try expectChunk(.{ .data = "JVA=", .base64 = true, .eof = false }, &streams, 7, "1", 0, 2);
    try testing.expect(!streams.close(testing.allocator, 8, "1"));
    try testing.expect(streams.close(testing.allocator, 7, "1"));
    try expectChunk(null, &streams, 7, "1", null, 100);
    // (Its number is free again: nothing is open under it.)
    var byte: [1]u8 = undefined;
    if (platform.readFileAt(file, 0, &byte)) |count| try testing.expect(count == 0 or byte[0] != '%') else |_| {}
}
