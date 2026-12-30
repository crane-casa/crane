//! A long message of a client's, read for no more than its command takes of it (GitHub #2329).
//!
//! `json_reader` makes a value of everything that is in a message, which is right for the short ones that nearly all are. What a client writes may be
//! as long as `websocket_server.max_message_bytes`, a value takes many times the bytes of the text that says it, and most of such a text is what
//! nobody here reads: a script's arguments, which the inspector takes from the text itself; members that the command does not name; a list of what the
//! command does not take, which is refused at its first item, as Chrome's readers do (third_party/inspector_protocol/crdtp/protocol_core.h, BSD-3: the
//! rule, not the code).

const std = @import("std");
const json_rpc = @import("json_rpc.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

/// The messages that are read here have more bytes than this.
pub const more_than = 64 * 1024;

/// `raw`'s value, as `json_rpc.parseValue` has it.
pub fn parse(arena: Allocator, raw: []const u8) !Value {
    // TODO(#2329): what is told above.
    return json_rpc.parseValue(arena, raw);
}

// ------------------------------------------------------------------------------------------- tests

const testing = std.testing;
const params_reader = @import("params.zig");
const protocol = @import("protocol/root.zig");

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
