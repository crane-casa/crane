//! The contexts that V8's inspector knows by another number than the host's clients
//! (GitHub #2181).
//!
//! V8 numbers a context as it is told of it, one after the other, and nobody can ask
//! for a number. A host may have told its clients of one before it was made
//! (engine.inspectorReserveContext). V8 is made to give it that number as long as no
//! later one is given out. If one is, it has another here, and the one is put in the
//! place of the other in each message that goes by.
//!
//! A message has such a number in very few places (`told`, `asked`), each told by the
//! names that lead to it from the message's own object. What a page says stands deeper,
//! or in a text, and is let be. A remote object's id has V8's number in it too: it is
//! V8's to read alone.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Numbers = struct {
    pairs: std.ArrayListUnmanaged(Pair) = .empty,

    const Pair = struct { host: c_int, v8: c_int };

    pub fn deinit(self: *Numbers, allocator: Allocator) void {
        self.pairs.deinit(allocator);
    }

    pub fn ensureRoom(self: *Numbers, allocator: Allocator) Allocator.Error!void {
        try self.pairs.ensureUnusedCapacity(allocator, 1);
    }

    /// There is room (`ensureRoom`).
    pub fn add(self: *Numbers, host: c_int, v8: c_int) void {
        self.pairs.appendAssumeCapacity(.{ .host = host, .v8 = v8 });
    }

    pub fn remove(self: *Numbers, host: c_int) void {
        for (self.pairs.items, 0..) |pair, i| if (pair.host == host) {
            _ = self.pairs.swapRemove(i);
            return;
        };
    }

    /// `text`, a message of V8's as inspector_json.zig writes it, with the host's numbers.
    pub fn toHost(self: *const Numbers, allocator: Allocator, text: *std.ArrayList(u8)) Allocator.Error!void {
        if (self.pairs.items.len == 0) return;
        var walk: Walk = .{ .text = text.items };
        while (walk.next(&told)) |place| {
            const its = std.fmt.parseInt(c_int, place, 10) catch continue;
            for (self.pairs.items) |pair| if (pair.v8 == its) {
                const at = walk.at - place.len;
                var buffer: [11]u8 = undefined;
                const new = buffer[0..std.fmt.printInt(&buffer, pair.host, 10, .lower, .{})];
                try text.replaceRange(allocator, at, place.len, new);
                walk.text = text.items;
                walk.at = at + new.len;
                break;
            };
        }
    }

    /// `message`, a client's command, with V8's numbers: OWNED, or null where it stays as it is.
    pub fn toV8(self: *const Numbers, allocator: Allocator, message: []const u8) Allocator.Error!?[]u8 {
        if (self.pairs.items.len == 0) return null;
        var walk: Walk = .{ .text = message };
        while (walk.next(&asked)) |place| {
            const its = std.fmt.parseInt(c_int, place, 10) catch continue;
            // (A command names one context, and V8 refuses a second.)
            for (self.pairs.items) |pair| if (pair.host == its)
                return try std.fmt.allocPrint(allocator, "{s}{d}{s}", .{ message[0 .. walk.at - place.len], pair.v8, message[walk.at..] });
        }
        return null;
    }
};

const Path = []const []const u8;

/// Where V8 names a context: an event's own, a new context, and the script that threw, in an event and in an answer.
const told = [_]Path{
    &.{ "params", "executionContextId" },
    &.{ "params", "context", "id" },
    &.{ "params", "exceptionDetails", "executionContextId" },
    &.{ "result", "exceptionDetails", "executionContextId" },
};

/// Where a client does.
const asked = [_]Path{
    &.{ "params", "contextId" },
    &.{ "params", "executionContextId" },
};

/// Goes through a message, which is one well-formed object, from number to number.
const Walk = struct {
    text: []const u8,
    at: usize = 0,
    depth: usize = 0,
    /// The names that lead to where it is, in the three outermost objects; none in an array.
    names: [deepest][]const u8 = @splat(""),

    const deepest = 3;

    /// The next number that stands at one of `paths`, and `at` is behind it.
    fn next(self: *Walk, paths: []const Path) ?[]const u8 {
        while (self.at < self.text.len) {
            const start = self.at;
            self.at += 1;
            switch (self.text[start]) {
                '{', '[' => {
                    self.depth += 1;
                    if (self.depth <= deepest) self.names[self.depth - 1] = "";
                },
                '}', ']' => self.depth -|= 1,
                '"' => {
                    const string = self.restOfString();
                    var behind = self.at;
                    while (behind < self.text.len and std.ascii.isWhitespace(self.text[behind])) behind += 1;
                    if (behind == self.text.len or self.text[behind] != ':') continue;
                    if (self.depth >= 1 and self.depth <= deepest) self.names[self.depth - 1] = string;
                },
                '-', '0'...'9' => {
                    while (self.at < self.text.len and switch (self.text[self.at]) {
                        '0'...'9', '.', 'e', 'E', '+', '-' => true,
                        else => false,
                    }) self.at += 1;
                    if (self.isAt(paths)) return self.text[start..self.at];
                },
                else => {},
            }
        }
        return null;
    }

    fn isAt(self: *const Walk, paths: []const Path) bool {
        if (self.depth == 0 or self.depth > deepest) return false;
        next: for (paths) |path| {
            if (path.len != self.depth) continue;
            for (path, self.names[0..self.depth]) |name, its| if (!std.mem.eql(u8, name, its)) continue :next;
            return true;
        }
        return false;
    }

    /// The string whose first quote was passed, as it is written, and its last quote passed.
    fn restOfString(self: *Walk) []const u8 {
        const start = self.at;
        while (std.mem.indexOfAnyPos(u8, self.text, self.at, "\"\\")) |mark| {
            self.at = @min(mark + if (self.text[mark] == '"') @as(usize, 1) else 2, self.text.len);
            if (self.text[mark] == '"') return self.text[start..mark];
        }
        self.at = self.text.len;
        return self.text[start..];
    }
};
