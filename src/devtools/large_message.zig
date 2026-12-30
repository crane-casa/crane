//! A long message of a client's, read for no more than its command takes of it (GitHub #2329).
//!
//! `json_reader` makes a value of everything that is in a message, which is right for the short ones that nearly all are. What a client writes may be
//! as long as `websocket_server.max_message_bytes`, a value takes many times the bytes of the text that says it, and most of such a text is what
//! nobody here reads: a script's arguments, which the inspector takes from the text itself; members that the command does not name; a list of what the
//! command does not take, which is refused at its first item, as Chrome's readers do (third_party/inspector_protocol/crdtp/protocol_core.h, BSD-3: the
//! rule, not the code).

const std = @import("std");
const json_rpc = @import("json_rpc.zig");
const protocol = @import("protocol/root.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

/// The messages that are read here have more bytes than this.
pub const more_than = 64 * 1024;

/// Where the first quote, escape or control character is from `from` on, or the end of `text`.
fn plainUntil(text: []const u8, from: usize) usize {
    const Block = @Vector(16, u8);
    var i = from;
    while (i + 16 <= text.len) : (i += 16) {
        const block: Block = text[i..][0..16].*;
        const ends = @as(u16, @bitCast(block == @as(Block, @splat('"')))) | @as(u16, @bitCast(block == @as(Block, @splat('\\')))) | @as(u16, @bitCast(block < @as(Block, @splat(0x20))));
        if (ends != 0) return i + @ctz(ends);
    }
    while (i < text.len and text[i] != '"' and text[i] != '\\' and text[i] >= 0x20) i += 1;
    return i;
}

/// The value of `written`, a number of JSON's, as std.json has it.
fn numberOf(arena: Allocator, written: []const u8) Reader.Error!Value {
    if (std.mem.indexOfAny(u8, written, ".eE") == null and !std.mem.eql(u8, written, "-0")) {
        if (std.fmt.parseInt(i64, written, 10)) |whole| return .{ .integer = whole } else |_| {}
    } else {
        const its = std.fmt.parseFloat(f64, written) catch return error.NotHere;
        if (std.math.isFinite(its)) return .{ .float = its };
    }
    return .{ .number_string = try arena.dupe(u8, written) };
}

/// A value within so many others is left to `json_rpc.parseValue`: each takes a frame of the stack here.
const deepest = 64;

/// What the envelope of a message has, whatever else is in it.
const Part = enum { id, method, sessionId, params };

/// `raw`'s value, with nothing but what its command may look at: of the message its `Part`s, of the parameters those that the protocol names for the
/// command, and of each no more than it takes to see that it is not of the command's kind (`misfit`). An error where the message is no JSON.
pub fn parse(arena: Allocator, raw: []const u8) (Reader.Error || error{SyntaxError})!Value {
    var reader: Reader = .{ .arena = arena, .text = raw };
    reader.space();
    // What is no object has nothing that is looked at.
    if (reader.at == raw.len or raw[reader.at] != '{') {
        try reader.skip();
        reader.space();
        return if (reader.at == raw.len) .null else error.SyntaxError;
    }
    var message: Members = .{};
    var seen: std.EnumSet(Part) = .empty;
    var method: Value = .null;
    // The parameters before the method that says what is in them.
    var params: ?[]const u8 = null;
    reader.at += 1;
    reader.space();
    if (!reader.takes('}')) while (true) {
        const name = try decoded(arena, try reader.memberName());
        reader.space();
        if (std.meta.stringToEnum(Part, name)) |part| {
            if (part == .params and !seen.contains(.method)) {
                const begin = reader.at;
                try reader.skip();
                params = raw[begin..reader.at];
            } else {
                const its = try value(&reader, if (part == .params) takenBy(method) else .scalar);
                if (part == .method) method = its;
                try message.put(arena, name, its);
            }
            if (seen.contains(part)) return error.SyntaxError;
            seen.insert(part);
        } else try reader.skip();
        reader.space();
        if (reader.takes('}')) break;
        if (!reader.takes(',')) return error.SyntaxError;
    };
    reader.space();
    if (reader.at != raw.len) return error.SyntaxError;
    if (params) |text| {
        var late: Reader = .{ .arena = arena, .text = text };
        try message.put(arena, "params", try value(&late, takenBy(method)));
    }
    return .{ .object = try message.object(arena) };
}

/// Where a text is read, and what is taken as JSON there.
const Reader = struct {
    arena: Allocator,
    text: []const u8,
    at: usize = 0,
    /// How many values the one that is made is within.
    within: u32 = 0,

    const Error = error{ OutOfMemory, NotHere };

    const Nest = enum(u1) { object, array };

    /// What a value is within, the innermost last: a bit for each, of which the last ones, up to a word, take no memory.
    const Nests = struct {
        word: u64 = 0,
        depth: usize = 0,
        before: std.ArrayList(u64) = .empty,

        fn push(self: *Nests, arena: Allocator, nest: Nest) Allocator.Error!void {
            if (self.depth != 0 and self.depth % 64 == 0) try self.before.append(arena, self.word);
            self.word = self.word << 1 | @backingInt(nest);
            self.depth += 1;
        }

        fn pop(self: *Nests) void {
            self.word >>= 1;
            self.depth -= 1;
            if (self.depth != 0 and self.depth % 64 == 0) self.word = self.before.pop().?;
        }
    };

    /// Past the value that begins here, which is JSON to its end. However deep it is, no frame of the stack for what is within.
    fn skip(self: *Reader) Error!void {
        var nests: Nests = .{};
        value: while (true) {
            self.space();
            if (self.at == self.text.len) return error.NotHere;
            switch (self.text[self.at]) {
                '{', '[' => |byte| {
                    const nest: Nest = if (byte == '{') .object else .array;
                    self.at += 1;
                    self.space();
                    if (!self.takes(endOf(nest))) {
                        try nests.push(self.arena, nest);
                        if (nest == .object) _ = try self.memberName();
                        continue :value;
                    }
                },
                '"' => _ = try self.quoted(),
                '-', '0'...'9' => _ = try self.number(),
                else => if (!self.takesAll("true") and !self.takesAll("false") and !self.takesAll("null")) return error.NotHere,
            }
            while (nests.depth != 0) {
                const nest: Nest = @fromBackingInt(@as(u1, @truncate(nests.word)));
                self.space();
                if (self.takes(',')) {
                    if (nest == .object) _ = try self.memberName();
                    continue :value;
                }
                if (!self.takes(endOf(nest))) return error.NotHere;
                nests.pop();
            }
            return;
        }
    }

    fn endOf(nest: Nest) u8 {
        return if (nest == .object) '}' else ']';
    }

    /// The name of a member, as it is written, and past its colon.
    fn memberName(self: *Reader) Error![]const u8 {
        self.space();
        const name = try self.quoted();
        self.space();
        return if (self.takes(':')) name else error.NotHere;
    }

    /// What is between the quotes of the string that begins here, as it is written. A lone surrogate is one of its characters, as Chrome's reader has it.
    fn quoted(self: *Reader) Error![]const u8 {
        if (!self.takes('"')) return error.NotHere;
        const text = self.text;
        const begin = self.at;
        var from = begin;
        while (true) {
            const end = plainUntil(text, from);
            if (end == text.len) return error.NotHere;
            switch (text[end]) {
                '"' => {
                    self.at = end + 1;
                    return if (std.unicode.utf8ValidateSlice(text[begin..end])) text[begin..end] else error.NotHere;
                },
                '\\' => switch (if (end + 1 == text.len) 0 else text[end + 1]) {
                    '"', '\\', '/', 'b', 'f', 'n', 'r', 't' => from = end + 2,
                    'u' => {
                        _ = try self.unit(end + 2);
                        from = end + 6;
                    },
                    else => return error.NotHere,
                },
                else => return error.NotHere,
            }
        }
    }

    /// The number that begins here, as RFC 8259 section 6 writes one.
    fn number(self: *Reader) Error![]const u8 {
        const begin = self.at;
        _ = self.takes('-');
        if (!self.takes('0')) try self.digits();
        if (self.takes('.')) try self.digits();
        if (self.takes('e') or self.takes('E')) {
            if (!self.takes('+')) _ = self.takes('-');
            try self.digits();
        }
        return self.text[begin..self.at];
    }

    fn digits(self: *Reader) Error!void {
        const begin = self.at;
        while (self.at < self.text.len and std.ascii.isDigit(self.text[self.at])) self.at += 1;
        if (self.at == begin) return error.NotHere;
    }

    /// The four digits of an escape's code unit.
    fn unit(self: *const Reader, at: usize) Error!u16 {
        if (at + 4 > self.text.len) return error.NotHere;
        var its: u16 = 0;
        for (self.text[at..][0..4]) |digit| its = its << 4 | (std.fmt.charToDigit(digit, 16) catch return error.NotHere);
        return its;
    }

    fn space(self: *Reader) void {
        while (self.at < self.text.len) switch (self.text[self.at]) {
            ' ', '\t', '\n', '\r' => self.at += 1,
            else => return,
        };
    }

    fn takes(self: *Reader, byte: u8) bool {
        if (self.at == self.text.len or self.text[self.at] != byte) return false;
        self.at += 1;
        return true;
    }

    fn takesAll(self: *Reader, word: []const u8) bool {
        if (!std.mem.startsWith(u8, self.text[self.at..], word)) return false;
        self.at += word.len;
        return true;
    }
};

/// The members of an object while they are read.
const Members = struct {
    names: std.ArrayList([]const u8) = .empty,
    values: std.ArrayList(Value) = .empty,

    fn put(self: *Members, arena: Allocator, name: []const u8, its: Value) Allocator.Error!void {
        try self.names.append(arena, name);
        try self.values.append(arena, its);
    }

    /// An error where a name is there twice, as std.json has it.
    fn object(self: *const Members, arena: Allocator) Reader.Error!std.json.ObjectMap {
        const made: std.json.ObjectMap = try .init(arena, self.names.items, self.values.items);
        for (self.names.items, 0..) |name, i| if (made.getIndex(name) != i) return error.NotHere;
        return made;
    }
};

/// What a command takes in one place of its parameters.
const Shape = union(enum) {
    /// Whatever there is.
    any,
    text,
    number,
    /// Neither a list nor an object.
    scalar,
    /// An object, of whose members only those that are neither are looked at.
    scalars,
    list: *const Shape,
    object: []const Member,

    const Member = struct { name: []const u8, shape: Shape };

    fn of(comptime T: type) Shape {
        return switch (@typeInfo(T)) {
            .optional => |optional| .of(optional.child),
            .int, .float => .number,
            .@"enum" => .text,
            .pointer => |pointer| if (pointer.child == u8) .text else .{ .list = &struct {
                const item: Shape = .of(pointer.child);
            }.item },
            .@"struct" => |structure| if (T == std.json.ObjectMap) .any else .{ .object = &struct {
                const members = all: {
                    var all: [structure.field_names.len]Member = undefined;
                    for (&all, structure.field_names, structure.field_types) |*member, name, Field| member.* = .{ .name = name, .shape = .of(Field) };
                    break :all all;
                };
            }.members },
            .bool => .scalar,
            else => .any,
        };
    }

    /// Whether what begins with `byte` may be of this kind.
    fn fits(self: Shape, byte: u8) bool {
        return switch (self) {
            .any => true,
            .text => byte == '"',
            .number => byte == '-' or std.ascii.isDigit(byte),
            .scalar => byte != '[' and byte != '{',
            .list => byte == '[',
            .scalars, .object => byte == '{',
        };
    }
};

fn takenBy(method: Value) Shape {
    return if (method == .string) shapeOf(method.string) else .scalars;
}

/// What the command `method` takes.
fn shapeOf(method: []const u8) Shape {
    // Crane's own, which come from within it.
    if (std.mem.indexOf(u8, method, "._crane") != null or std.mem.startsWith(u8, method, "Crane.")) return .any;
    const dot = std.mem.indexOfScalar(u8, method, '.') orelse return .scalars;
    // The inspector's read the message itself.
    if ((protocol.findMethod(method) orelse return .scalars).domain.origin() == .js_protocol) return .scalars;
    inline for (@typeInfo(protocol.Domain).@"enum".field_names) |domain| {
        // hasdecl: protocol/root.zig declares each domain that Crane has pub, and each of these its CommandName pub (dispatch.zig dispatchIn).
        if (comptime @hasDecl(protocol, domain) and @hasDecl(@field(protocol, domain), "CommandName")) if (std.mem.eql(u8, method[0..dot], domain)) {
            switch (std.meta.stringToEnum(@field(protocol, domain).CommandName, method[dot + 1 ..]) orelse return .scalars) {
                inline else => |command| return comptime .of(@field(@field(protocol, domain), @tagName(command)).Params),
            }
        };
    }
    return .scalars;
}

/// The byte that is next, past white space.
fn next(reader: *Reader) Reader.Error!u8 {
    reader.space();
    return if (reader.at == reader.text.len) error.NotHere else reader.text[reader.at];
}

/// The value that begins here, as `shape`.
fn value(reader: *Reader, shape: Shape) Reader.Error!Value {
    const arena = reader.arena;
    const first = try next(reader);
    if (reader.within == deepest) {
        const begin = reader.at;
        try reader.skip();
        return json_rpc.parseValue(arena, reader.text[begin..reader.at]) catch |err| if (err == error.OutOfMemory) error.OutOfMemory else error.NotHere;
    }
    reader.within += 1;
    defer reader.within -= 1;
    switch (first) {
        '"' => return .{ .string = try decoded(arena, try reader.quoted()) },
        '[' => if (shape == .list or shape == .any) return .{ .array = try list(reader, if (shape == .list) shape.list.* else .any) },
        '{' => if (shape == .object or shape == .scalars or shape == .any) return .{ .object = try object(reader, shape) },
        't' => return if (reader.takesAll("true")) .{ .bool = true } else error.NotHere,
        'f' => return if (reader.takesAll("false")) .{ .bool = false } else error.NotHere,
        'n' => return if (reader.takesAll("null")) .null else error.NotHere,
        else => return numberOf(arena, try reader.number()),
    }
    try reader.skip();
    return misfit(arena, first);
}

/// In the place of a list or an object where the command takes none: one that is refused as it would be, for no kind of value is read from it.
/// (std.json reads a text from a list of numbers too, which no client writes and Chrome refuses.)
fn misfit(arena: Allocator, byte: u8) Allocator.Error!Value {
    if (byte == '{') return .{ .object = .empty };
    var items: std.json.Array = .init(arena);
    try items.append(.{ .array = .init(arena) });
    return .{ .array = items };
}

/// The list that begins here, as far as its first item that is not of `shape`, which refuses it.
fn list(reader: *Reader, shape: Shape) Reader.Error!std.json.Array {
    var items: std.json.Array = .init(reader.arena);
    reader.at += 1;
    reader.space();
    if (reader.takes(']')) return items;
    // Room for all of them, once.
    var ahead = reader.*;
    var count: usize = 0;
    while (true) {
        if (!shape.fits(try next(&ahead))) break;
        try ahead.skip();
        count += 1;
        ahead.space();
        if (!ahead.takes(',')) break;
    }
    try items.ensureTotalCapacityPrecise(count + 1);
    while (true) {
        if (!shape.fits(try next(reader))) {
            items.appendAssumeCapacity(try misfit(reader.arena, '['));
            // Past the rest of the list.
            while (true) {
                try reader.skip();
                reader.space();
                if (!reader.takes(',')) break;
            }
            return if (reader.takes(']')) items else error.NotHere;
        }
        items.appendAssumeCapacity(try value(reader, shape));
        reader.space();
        if (!reader.takes(',')) return if (reader.takes(']')) items else error.NotHere;
    }
}

fn object(reader: *Reader, shape: Shape) Reader.Error!std.json.ObjectMap {
    var members: Members = .{};
    reader.at += 1;
    reader.space();
    if (reader.takes('}')) return .empty;
    while (true) {
        const written = try reader.memberName();
        const first = try next(reader);
        const its: ?Shape = if (shape == .any) .any else if (shape == .scalars) (if (Shape.fits(.scalar, first)) .scalar else null) else for (shape.object) |member| {
            if (std.mem.eql(u8, member.name, written) or (std.mem.indexOfScalar(u8, written, '\\') != null and std.mem.eql(u8, member.name, try decoded(reader.arena, written)))) break member.shape;
        } else null;
        if (its) |kind| {
            try members.put(reader.arena, try decoded(reader.arena, written), try value(reader, kind));
        } else try reader.skip();
        reader.space();
        if (!reader.takes(',')) return if (reader.takes('}')) members.object(reader.arena) else error.NotHere;
    }
}

/// The string that `written` stands for, between its quotes, in `arena`; a lone surrogate in WTF-8 (`json_rpc.parseValue`).
fn decoded(arena: Allocator, written: []const u8) Reader.Error![]const u8 {
    const out = try arena.dupe(u8, written);
    var from = std.mem.indexOfScalar(u8, written, '\\') orelse return out;
    var to = from;
    while (from < written.len) {
        if (written[from] != '\\') {
            const end = std.mem.indexOfScalarPos(u8, written, from, '\\') orelse written.len;
            @memcpy(out[to..][0 .. end - from], written[from..end]);
            to += end - from;
            from = end;
            continue;
        }
        const one: u8 = switch (written[from + 1]) {
            'b' => 0x08,
            'f' => 0x0C,
            'n' => '\n',
            'r' => '\r',
            't' => '\t',
            'u' => {
                var point: u21 = try unitAt(written, from);
                from += 6;
                if (std.unicode.utf16IsHighSurrogate(@intCast(point)) and std.mem.startsWith(u8, written[from..], "\\u")) {
                    const low = try unitAt(written, from);
                    if (std.unicode.utf16IsLowSurrogate(low)) {
                        point = std.unicode.utf16DecodeSurrogatePair(&.{ @intCast(point), low }) catch return error.NotHere;
                        from += 6;
                    }
                }
                to += std.unicode.wtf8Encode(point, out[to..]) catch return error.NotHere;
                continue;
            },
            else => |same| same,
        };
        out[to] = one;
        to += 1;
        from += 2;
    }
    return out[0..to];
}

/// The code unit of the escape at `at`, of which there are four digits (`Reader.quoted`).
fn unitAt(written: []const u8, at: usize) Reader.Error!u16 {
    return std.fmt.parseInt(u16, written[at + 2 ..][0..4], 16) catch error.NotHere;
}

// ------------------------------------------------------------------------------------------- tests

const testing = std.testing;
const params_reader = @import("params.zig");

/// `begin`, `one` as many times as it takes to be a long message, and `end`.
fn long(begin: []const u8, one: []const u8, end: []const u8) ![]u8 {
    const count = 4 * more_than / one.len;
    const text = try testing.allocator.alloc(u8, begin.len + count * one.len + end.len);
    @memcpy(text[0..begin.len], begin);
    for (0..count) |i| @memcpy(text[begin.len + i * one.len ..][0..one.len], one);
    @memcpy(text[begin.len + count * one.len ..], end);
    return text;
}

/// How many bytes `text` takes to be read as a message and, where there is a type for them, as the parameters `Params`.
const Taken = struct {
    arena: std.heap.ArenaAllocator,
    counting: testing.FailingAllocator = undefined,
    command: json_rpc.Command = undefined,

    fn init(self: *Taken, text: []const u8) !void {
        self.* = .{ .arena = .init(testing.allocator) };
        self.counting = .init(self.arena.allocator(), .{});
        errdefer self.arena.deinit();
        const parsed = try json_rpc.parse(self.counting.allocator(), text);
        if (parsed == .failure) return error.NoCommand;
        self.command = parsed.command;
    }

    fn deinit(self: *Taken) void {
        self.arena.deinit();
    }
};

test "a list of what the command does not take is refused before there is room for it" {
    inline for (.{
        .{ protocol.Fetch.enable, "\"patterns\":[1", ",1" },
        .{ protocol.Fetch.enable, "\"patterns\":[{}", ",\"a\"" },
        .{ protocol.Network.setCookies, "\"cookies\":[1", ",1" },
        .{ protocol.Input.dispatchTouchEvent, "\"type\":\"touchStart\",\"touchPoints\":[1", ",1" },
        .{ protocol.Network.setBlockedURLs, "\"urls\":[1", ",1" },
        .{ protocol.DOM.pushNodesByBackendIdsToFrontend, "\"backendNodeIds\":[[1]", ",[1]" },
    }) |case| {
        const text = try long("{\"id\":1,\"method\":\"" ++ case[0].method ++ "\",\"params\":{" ++ case[1], case[2], "]}}");
        defer testing.allocator.free(text);
        var taken: Taken = undefined;
        try taken.init(text);
        defer taken.deinit();
        try testing.expectError(error.UnexpectedToken, params_reader.read(case[0].Params, taken.counting.allocator(), taken.command.params));
        errdefer std.debug.print("{s}: {d} bytes for {d}\n", .{ case[1], taken.counting.allocated_bytes, text.len });
        try testing.expect(taken.counting.allocated_bytes < 4096);
    }
}

test "what the inspector takes from the message itself, and what no command names, takes no room" {
    inline for (.{
        .{ "Runtime.evaluate", "\"expression\":\"1\",\"contextId\":7,\"a\":[1", ",1", "]" },
        .{ "Runtime.callFunctionOn", "\"functionDeclaration\":\"a\",\"contextId\":7,\"arguments\":[{\"value\":1}", ",{\"value\":[1]}", "]" },
        .{ "Page.reload", "\"contextId\":[1", ",1", "],\"ignoreCache\":true" },
        .{ "Page.reload", "\"a\":{\"b\":[1", ",{\"c\":[1,\"]\\\"\"]}", "]},\"ignoreCache\":true" },
        .{ "No.such", "\"a\":[1", ",1", "]" },
    }) |case| {
        const text = try long("{\"id\":1,\"method\":\"" ++ case[0] ++ "\",\"params\":{" ++ case[1], case[2], case[3] ++ "},\"sessionId\":\"s\"}");
        defer testing.allocator.free(text);
        var taken: Taken = undefined;
        try taken.init(text);
        defer taken.deinit();
        errdefer std.debug.print("{s}: {d} bytes for {d}\n", .{ case[0], taken.counting.allocated_bytes, text.len });
        try testing.expectEqualStrings("s", taken.command.session_id);
        try testing.expectEqualStrings(case[0], taken.command.method);
        if (std.mem.startsWith(u8, case[0], "Runtime.")) try testing.expectEqual(7, taken.command.params.object.get("contextId").?.integer);
        if (std.mem.startsWith(u8, case[0], "Page.")) try testing.expect((try params_reader.read(protocol.Page.reload.Params, taken.counting.allocator(), taken.command.params)).ignoreCache.?);
        try testing.expect(taken.counting.allocated_bytes < 4096);
    }
}

test "past a value, however deep it is, and no further; not past what is none" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_]usize{ 0, 1, 63, 64, 65, 127, 128, 129, 200_000 }) |depth| {
        var text: std.ArrayList(u8) = .empty;
        for (0..depth) |i| try text.appendSlice(arena, if (i % 3 == 0) "{\"]\" :" else " [ 1 , ");
        try text.appendSlice(arena, "-1.5e3");
        var i = depth;
        while (i != 0) {
            i -= 1;
            try text.append(arena, if (i % 3 == 0) '}' else ']');
        }
        const end = text.items.len;
        try text.append(arena, ']');
        var reader: Reader = .{ .arena = arena, .text = text.items };
        try reader.skip();
        try testing.expectEqual(end, reader.at);
        // Made as a value, it is what std.json has.
        reader.at = 0;
        const made = try value(&reader, .any);
        try testing.expectEqual(end, reader.at);
        if (depth < 200) try testing.expectEqualStrings(try std.json.Stringify.valueAlloc(arena, try std.json.parseFromSliceLeaky(Value, arena, text.items[0..end], .{}), .{}), try std.json.Stringify.valueAlloc(arena, made, .{}));
        // The outermost is closed by what closes the other kind.
        if (depth == 0) continue;
        text.items[end - 1] = ']';
        reader.at = 0;
        try testing.expectError(error.NotHere, reader.skip());
    }
}

test "a long list that the command takes has room once" {
    const text = try long("{\"id\":1,\"method\":\"Network.setBlockedURLs\",\"params\":{\"urls\":[\"a\"", ",\"a\"", "]}}");
    defer testing.allocator.free(text);
    var taken: Taken = undefined;
    try taken.init(text);
    defer taken.deinit();
    const count = taken.command.params.object.get("urls").?.array.items.len;
    try testing.expectEqual(more_than + 1, count);
    errdefer std.debug.print("{d} bytes for {d} items\n", .{ taken.counting.allocated_bytes, count });
    try testing.expect(taken.counting.allocated_bytes <= count * (@sizeOf(Value) + 1) * 11 / 10);
}

/// `text` made long by white space, which says nothing, reads as `text` does: the same command, or the same refusal.
fn expectSameAsShort(text: []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const padded = try arena.alloc(u8, text.len + more_than + 1);
    @memset(padded, ' ');
    @memcpy(padded[0..text.len], text);
    const want = try json_rpc.parse(arena, text);
    const got = try json_rpc.parse(arena, padded);
    try testing.expectEqual(std.meta.activeTag(want), std.meta.activeTag(got));
    switch (want) {
        .failure => |failure| {
            try testing.expectEqual(failure.code, got.failure.code);
            try testing.expectEqualStrings(failure.message, got.failure.message);
            try testing.expectEqual(failure.id, got.failure.id);
            try testing.expectEqualStrings(failure.session_id, got.failure.session_id);
        },
        .command => |command| {
            try testing.expectEqual(command.id, got.command.id);
            try testing.expectEqualStrings(command.method, got.command.method);
            try testing.expectEqualStrings(command.session_id, got.command.session_id);
            inline for (.{ protocol.Fetch.enable, protocol.Emulation.setGeolocationOverride, protocol.Network.setCookies }) |C| if (std.mem.eql(u8, command.method, C.method)) {
                const params = params_reader.read(C.Params, arena, command.params) catch |err| return testing.expectError(err, params_reader.read(C.Params, arena, got.command.params));
                try testing.expectEqualDeep(params, try params_reader.read(C.Params, arena, got.command.params));
            };
            if (std.mem.indexOf(u8, command.method, "_crane") != null) try testing.expectEqualStrings(try std.json.Stringify.valueAlloc(arena, command.params, .{}), try std.json.Stringify.valueAlloc(arena, got.command.params, .{}));
        },
    }
}

test "a long message is the message that a short one is" {
    for ([_][]const u8{
        "{\"id\":1,\"method\":\"Fetch.enable\",\"params\":{\"patterns\":[{\"urlPattern\":\"*\\u00e9\\ud83d\\ude00\\n\",\"requestStage\":\"Response\"},{}],\"handleAuthRequests\":true,\"b\":[{}]}}",
        " { \"params\" : { \"patterns\" : [ ] } , \"sessionId\" : \"s\" , \"method\" : \"Fetch.enable\" , \"\\u0069d\" : 2 , \"more\" : [ [ ] , { } , null , -0.5e+3 ] } ",
        "{\"id\":1,\"method\":\"Fetch.enable\",\"params\":{\"patterns\":[{\"urlPattern\":\"a\\ud800b\"}]}}",
        "{\"id\":1,\"method\":\"Fetch.enable\",\"params\":{\"patterns\":{}}}",
        "{\"id\":1,\"method\":\"Fetch.enable\",\"params\":{\"patterns\":[{\"requestStage\":\"No\"}]}}",
        "{\"id\":1,\"method\":\"Fetch.enable\",\"params\":{\"patterns\":[{},null]}}",
        "{\"id\":1,\"method\":\"Fetch.enable\",\"params\":null}",
        "{\"id\":1,\"method\":\"Fetch.enable\"}",
        "{\"id\":1,\"method\":\"Fetch.enable\",\"params\":[]}",
        "{\"id\":1,\"method\":\"Fetch.enable\",\"params\":7}",
        "{\"id\":3,\"method\":\"Emulation.setGeolocationOverride\",\"params\":{\"latitude\":1.5,\"longitude\":-2,\"accuracy\":1e300}}",
        "{\"id\":3,\"method\":\"Emulation.setGeolocationOverride\",\"params\":{\"latitude\":1e400}}",
        "{\"id\":3,\"method\":\"Emulation.setGeolocationOverride\",\"params\":{\"latitude\":[1]}}",
        "{\"id\":3,\"method\":\"Network.setCookies\",\"params\":{\"cookies\":[{\"name\":\"a\",\"value\":\"\\\"b\\\"\",\"expires\":1.5,\"sourcePort\":80,\"partitionKey\":{\"topLevelSite\":\"https://a.test\",\"hasCrossSiteAncestor\":false}}]}}",
        "{\"id\":3,\"method\":\"Input._craneClickElement\",\"params\":{\"a\":[{\"b\":[1,\"\\u0041\",[]]}]}}",
        "{\"id\":3,\"method\":\"Input._craneClickElement\",\"params\":{\"a\":[0,-0,-0.0,1.0,1e2,9223372036854775807,9223372036854775808,-9223372036854775808,1e400,-1E-400]}}",
        "{\"id\":3,\"method\":\"No.such\",\"params\":{\"a\":[1]}}",
        "{\"id\":\"3\",\"method\":\"a\"}",
        "{\"id\":[3],\"method\":\"a\",\"sessionId\":\"s\"}",
        "{\"id\":3,\"method\":{\"a\":1}}",
        "{\"id\":3,\"method\":7}",
        "{\"id\":3,\"method\":\"a\",\"sessionId\":[]}",
        "{\"method\":\"a\"}",
        "{}",
        "[1,2]",
        "7",
        "\"a\"",
        "",
        "{\"id\":1,\"id\":2,\"method\":\"a\"}",
        "{\"id\":1,\"method\":\"a\"",
        "{\"id\":1,\"method\":\"a\",}",
        "{\"id\":1,\"method\":\"a\"}}",
        "{\"id\":1,\"method\":\"a\",\"b\":[1,]}",
        "{\"id\":1,\"method\":\"a\",\"b\":[1}}",
        "{\"id\":1,\"method\":\"a\",\"b\":{\"c\"}}",
        "{\"id\":1,\"method\":\"a\",\"b\":{\"c\":1,}}",
        "{\"id\":1,\"method\":\"a\",\"b\":01}",
        "{\"id\":1,\"method\":\"a\",\"b\":tru}",
        "{\"id\":1,\"method\":\"a\",\"b\":\"\\x\"}",
        "{\"id\":1,\"method\":\"a\",\"b\":\"\\u12\"}",
        "{\"id\":1,\"method\":\"a\",\"b\":\"\xc3\"}",
        "{\"id\":1,\"method\":\"a\",\"b\":\"\x01\"}",
        "{\"id\":1,\"method\":\"a\",\"b\":\"c",
        "\xEF\xBB\xBF{\"id\":1,\"method\":\"a\"}",
    }) |text| {
        errdefer std.debug.print("{s}\n", .{text});
        try expectSameAsShort(text);
    }
}

test "whatever text is a message, or none, is so where it is long" {
    var random_state: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = random_state.random();
    const parts = [_][]const u8{
        "{",                 "}",       "[",      "]",    ",",    ":",     "\"",   "\"a\"", "\"patterns\":", "\"urlPattern\":\"a\"", "\"handleAuthRequests\":", "1",
        "\"requestStage\":", "\"id\":", "-",      "0",    ".5",   "e5",    "true", "false", "null",          " ",                    "\\u0061",                 "\\n",
        "\\ud83d",           "\\ude00", "\u{e9}", "\xc3", "\x01", "[1,2]", "{}",   "[]",    "{\"a\":1}",
    };
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    for (0..3_000) |_| {
        text.items.len = 0;
        const begun = random.uintLessThan(usize, 4);
        try text.appendSlice(testing.allocator, ([_][]const u8{ "", "{\"id\":1,\"method\":\"Fetch.enable\",\"params\":", "{\"id\":1,\"method\":\"Fetch.enable\",\"params\":{\"patterns\":[{", "{\"id\":1,\"method\":\"Input._craneA\",\"params\":{" })[begun]);
        for (0..random.uintLessThan(usize, 8)) |_| try text.appendSlice(testing.allocator, parts[random.uintLessThan(usize, parts.len)]);
        if (random.boolean()) try text.appendSlice(testing.allocator, ([_][]const u8{ "}", "}", "}]}}", "}}" })[begun]);
        errdefer std.debug.print("the text: {s}\n", .{text.items});
        try expectSameAsShort(text.items);
    }
}
