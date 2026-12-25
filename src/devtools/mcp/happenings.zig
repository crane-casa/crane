//! What has happened on a page, one thing after the other, for the tool that waits for the first of several (tools/events.zig, GitHub #1494).
//!
//! The collectors keep a page's messages and its requests apart, each in the order in which they began. A wait needs them in the order in
//! which they came, with what no collector keeps: the messages of a WebSocket and of an event stream, a navigation, a dialog, a download,
//! a page that the page opened. An entry of this log names a message or a request by its number in its collector, and has the text of what
//! is kept nowhere else.
//!
//! Its beginning is moved by each tool that acts on the page (`mark`), so that a wait after a click counts what the click has brought, and by
//! each wait that has told something, to behind it.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Kind = enum { console, request, websocket, eventsource, navigation, dialog, download, page };

pub const Happening = struct {
    /// Counts the page's happenings, from 1.
    number: u64,
    kind: Kind,
    /// A message's or a request's number in its collector (msgid, reqid), or the id of the page that was opened.
    ref: u32 = 0,
    /// Where it came from or leads to. Null where it has none, or where `ref` has it.
    url: ?[]u8 = null,
    /// Its words, where `ref` has them not.
    text: ?[]u8 = null,

    fn deinit(self: *Happening, allocator: Allocator) void {
        if (self.url) |url| allocator.free(url);
        if (self.text) |text| allocator.free(text);
    }

    fn size(self: *const Happening) usize {
        return (if (self.url) |url| url.len else 0) + (if (self.text) |text| text.len else 0);
    }
};

pub const Log = struct {
    list: std.ArrayList(Happening) = .empty,
    /// The number of the next one.
    next: u64 = 1,
    /// Where a wait begins to look.
    from: u64 = 1,
    /// Of all the texts.
    bytes: usize = 0,

    /// An agent looks at a page seconds after it has acted on it. A page that has done more than this since then tells the newest of it.
    const most = 1000;
    const most_bytes = 1 << 20;
    /// Of one text or address: a socket may bring megabytes at once.
    const most_of_one = 64 << 10;

    pub fn deinit(self: *Log, allocator: Allocator) void {
        for (self.list.items) |*one| one.deinit(allocator);
        self.list.deinit(allocator);
    }

    pub fn add(self: *Log, allocator: Allocator, kind: Kind, ref: u32, url: ?[]const u8, text: ?[]const u8) !void {
        try self.list.ensureUnusedCapacity(allocator, 1);
        const its_url: ?[]u8 = if (url) |all| try allocator.dupe(u8, whole(all)) else null;
        errdefer if (its_url) |copy| allocator.free(copy);
        const its_text: ?[]u8 = if (text) |all| try allocator.dupe(u8, whole(all)) else null;
        const one: Happening = .{ .number = self.next, .kind = kind, .ref = ref, .url = its_url, .text = its_text };
        self.list.appendAssumeCapacity(one);
        self.next += 1;
        self.bytes += one.size();
        if (self.list.items.len <= most and self.bytes <= most_bytes) return;
        // A quarter at once, so that a page that speaks all the time does not move the whole list for each word.
        var gone: usize = 0;
        while (gone < self.list.items.len - 1 and (gone < most / 4 or self.bytes > most_bytes)) : (gone += 1) {
            self.bytes -= self.list.items[gone].size();
            self.list.items[gone].deinit(allocator);
        }
        self.list.replaceRangeAssumeCapacity(0, gone, &.{});
    }

    /// `text` as far as `most_of_one`, to the end of a character.
    fn whole(text: []const u8) []const u8 {
        if (text.len <= most_of_one) return text;
        var end: usize = most_of_one;
        while (end > 0 and text[end] & 0xc0 == 0x80) end -= 1;
        return text[0..end];
    }

    /// Those from `number` on.
    pub fn since(self: *const Log, number: u64) []const Happening {
        const items = self.list.items;
        if (items.len == 0 or number > items[items.len - 1].number) return &.{};
        return items[number -| items[0].number..];
    }

    /// A tool acts on the page: what has been so far is of no interest to a wait after it.
    pub fn mark(self: *Log) void {
        self.from = self.next;
    }
};

test "a log keeps the newest thousand and a mebibyte, and gives what came from a number on" {
    const allocator = std.testing.allocator;
    var log: Log = .{};
    defer log.deinit(allocator);
    try std.testing.expectEqual(0, log.since(1).len);
    for (0..Log.most + 1) |i| try log.add(allocator, .console, @intCast(i), null, null);
    try std.testing.expectEqual(Log.most + 1 - Log.most / 4, log.list.items.len);
    try std.testing.expectEqual(Log.most + 1, log.list.items[log.list.items.len - 1].number);
    // From before the oldest that is there: all of them.
    try std.testing.expectEqual(log.list.items.len, log.since(1).len);
    try std.testing.expectEqual(2, log.since(Log.most).len);
    log.mark();
    try std.testing.expectEqual(0, log.since(log.from).len);
    // Of a text as long as a socket likes, the first 64 KiB, and no half of a character.
    const long = try allocator.alloc(u8, 1 << 20);
    defer allocator.free(long);
    @memset(long, 'x');
    @memcpy(long[Log.most_of_one - 1 ..][0..2], "\u{e9}");
    try log.add(allocator, .websocket, 0, "ws://a.test/", long);
    try std.testing.expectEqual(Log.most_of_one - 1, log.since(log.from)[0].text.?.len);
    for (0..40) |_| try log.add(allocator, .websocket, 0, null, long);
    try std.testing.expect(log.bytes <= Log.most_bytes);
    var bytes: usize = 0;
    for (log.list.items) |*one| bytes += one.size();
    try std.testing.expectEqual(bytes, log.bytes);
}
