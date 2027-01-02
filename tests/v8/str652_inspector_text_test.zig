//! The text of the inspector's messages (GitHub #845; src/runtime/engines/v8/
//! inspector_json.zig).
//!
//! V8 answers a command in its protocol library's binary form, and writes the
//! JSON itself for a session that asks for it. That writer stops at 300 levels,
//! and V8 then ends the process, in a release too: a client that read a value of
//! 299 arrays in one another lost its browser. V8 makes a value by value of up
//! to 1,000 levels, and says so past that.
//!
//! The text itself must not change with who writes it: the second test holds an
//! answer with every kind of value in it as V8's own writer made it.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const inspector_json = @import("v8").inspector_json;
const rounds_lib = @import("handle_rounds.zig");
const instruction_count = @import("instruction_count");

const supported = engine.capabilities.inspector_protocol != .unsupported;

/// A session of the inspector over one realm.
const Session = struct {
    page: rounds_lib.Page = undefined,
    inspector: *engine.InspectorSession = undefined,
    messages: std.ArrayList([]u8) = .empty,

    fn start(self: *Session) !void {
        try self.page.start("https://str652-inspector.test");
        errdefer self.page.end();
        self.inspector = try engine.inspectorConnect(self.page.agent, 1, .{ .context = self, .send = receive });
        errdefer engine.inspectorDisconnect(self.inspector);
        _ = try engine.inspectorContextCreated(&.{ .realm = self.page.realm, .group = 1, .origin = "https://str652-inspector.test", .aux_data = "{\"isDefault\":true}", .is_default = true });
    }

    fn end(self: *Session) void {
        engine.inspectorDisconnect(self.inspector);
        self.page.end();
        for (self.messages.items) |message| testing.allocator.free(message);
        self.messages.deinit(testing.allocator);
    }

    fn receive(context: ?*anyopaque, message: []const u8) void {
        const self: *Session = @ptrCast(@alignCast(context.?));
        const copy = testing.allocator.dupe(u8, message) catch @panic("out of memory");
        self.messages.append(testing.allocator, copy) catch @panic("out of memory");
    }

    /// The text of the answer to a command.
    fn ask(self: *Session, method: []const u8, params: []const u8) ![]const u8 {
        const command = try std.fmt.allocPrint(testing.allocator, "{{\"id\":7,\"method\":\"{s}\",\"params\":{s}}}", .{ method, params });
        defer testing.allocator.free(command);
        const before = self.messages.items.len;
        engine.inspectorDispatch(self.inspector, command);
        for (self.messages.items[before..]) |message| if (std.mem.startsWith(u8, message, "{\"id\":7,")) return message;
        return error.NoAnswer;
    }

    /// The text of the answer to Runtime.evaluate by value.
    fn read(self: *Session, expression: []const u8) ![]const u8 {
        const params = try std.fmt.allocPrint(testing.allocator, "{{\"expression\":{f},\"returnByValue\":true}}", .{std.json.fmt(expression, .{})});
        defer testing.allocator.free(params);
        return self.ask("Runtime.evaluate", params);
    }

    /// The text of the message that `needle` is in.
    fn having(self: *const Session, needle: []const u8) ![]const u8 {
        for (self.messages.items) |message| if (std.mem.find(u8, message, needle) != null) return message;
        return error.NoSuchMessage;
    }
};

test "a value is answered at every depth at which V8 makes one, and the session goes on" {
    if (!supported) return error.SkipZigTest;
    var session: Session = .{};
    try session.start();
    defer session.end();
    for ([_]usize{ 1, 298, 299, 300, 400, 1000 }) |depth| {
        const expression = try std.fmt.allocPrint(testing.allocator, "(n => {{ let a = []; for (let i = 1; i < n; i++) a = [a]; return a; }})({d})", .{depth});
        defer testing.allocator.free(expression);
        const expected = try testing.allocator.alloc(u8, 2 * depth);
        defer testing.allocator.free(expected);
        @memset(expected[0..depth], '[');
        @memset(expected[depth..], ']');
        const whole = try std.fmt.allocPrint(testing.allocator, "{{\"id\":7,\"result\":{{\"result\":{{\"type\":\"object\",\"value\":{s}}}}}}}", .{expected});
        defer testing.allocator.free(whole);
        try testing.expectEqualStrings(whole, try session.read(expression));
    }
    try testing.expectEqualStrings(
        "{\"id\":7,\"error\":{\"code\":-32000,\"message\":\"Object reference chain is too long\"}}",
        try session.read("(n => { let a = []; for (let i = 1; i < n; i++) a = [a]; return a; })(1001)"),
    );
    try testing.expectEqualStrings("{\"id\":7,\"result\":{\"result\":{\"type\":\"number\",\"value\":42,\"description\":\"42\"}}}", try session.read("6 * 7"));
}

const every_kind =
    \\({
    \\  ints: [0, -1, 23, 24, -24, -25, 255, 256, -256, -257, 65535, 65536, 2147483647, -2147483648],
    \\  doubles: [2147483648, -2147483649, 1e15, 2 ** 53, 1e18, 2 ** 63, -(2 ** 63), 1e19, 1e20, 123456789012345680000, 1e21, -1e21,
    \\    1.5, 0.1, -0.5, 1 / 3, 1e-6, 1e-7, 1.25e-10, 5e-324, 1.7976931348623157e308, 123456789.125, 4.35, 9007199254740993.5, -0, NaN, Infinity, -Infinity],
    \\  text: ['', 'plain', '"q" \\ /', '\b\f\n\r\t\v', '\0\x01\x1f', '\x7f', 'caf\u00e9', '\u4e2d\u6587', '\u{1F600}', '\ud800', '\udc00x',
    \\    'a"\u00e9\\\n\ud83d', '\u2028\u2029', '\u0080\u00ff\u0100', '<a href="x">&amp;</a>'],
    \\  'key "q" \\ \n \u00e9': true, '': 1, 'a\tb': [],
    \\  empty: [[], {}, [[]], { a: {} }, [[], []]],
    \\  other: [null, true, false, undefined, [null]],
    \\})
;

/// The answer to `every_kind`, recorded from V8 15.7.112.43's own JSON writer.
const every_kind_text = "{\"id\":7,\"result\":{\"result\":{\"type\":\"object\",\"value\":{" ++
    "\"ints\":[0,-1,23,24,-24,-25,255,256,-256,-257,65535,65536,2147483647,-2147483648]," ++
    "\"doubles\":[2147483648,-2147483649,1000000000000000,9007199254740992,1000000000000000000,9223372036854776000.0,-9223372036854775808," ++
    "10000000000000000000.0,100000000000000000000.0,123456789012345680000.0,1e+21,-1e+21," ++
    "1.5,0.1,-0.5,0.3333333333333333,0.000001,1e-7,1.25e-10,5e-324,1.7976931348623157e+308,123456789.125,4.35,9007199254740994,0,null,null,null]," ++
    "\"text\":[\"\",\"plain\",\"\\\"q\\\" \\\\ /\",\"\\b\\f\\n\\r\\t\\u000b\",\"\\u0000\\u0001\\u001f\",\"\x7f\",\"caf\\u00e9\",\"\\u4e2d\\u6587\",\"\\ud83d\\ude00\",\"\\ud800\",\"\\udc00x\"," ++
    "\"a\\\"\\u00e9\\\\\\n\\ud83d\",\"\\u2028\\u2029\",\"\\u0080\\u00ff\\u0100\",\"<a href=\\\"x\\\">&amp;</a>\"]," ++
    "\"key \\\"q\\\" \\\\ \\n \\u00e9\":true,\"\":1,\"a\\tb\":[]," ++
    "\"empty\":[[],{},[[]],{\"a\":{}},[[],[]]]," ++
    "\"other\":[null,true,false,null,[null]]}}}}";

test "an answer's text is the one V8's own writer made, for every kind of value" {
    if (!supported) return error.SkipZigTest;
    var session: Session = .{};
    try session.start();
    defer session.end();
    try testing.expectEqualStrings(every_kind_text, try session.read(every_kind));
}

test "bytes are base64, and an event is written like an answer" {
    if (!supported) return error.SkipZigTest;
    var session: Session = .{};
    try session.start();
    defer session.end();
    _ = try session.ask("Debugger.enable", "{}");
    // The smallest module there is, whose eight bytes take a pad.
    _ = try session.read("new WebAssembly.Module(new Uint8Array([0, 0x61, 0x73, 0x6d, 1, 0, 0, 0])); 1");
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, try session.having("\"scriptLanguage\":\"WebAssembly\""), .{});
    defer parsed.deinit();
    try testing.expectEqualStrings("Debugger.scriptParsed", parsed.value.object.get("method").?.string);
    const script = parsed.value.object.get("params").?.object.get("scriptId").?.string;
    const params = try std.fmt.allocPrint(testing.allocator, "{{\"scriptId\":\"{s}\"}}", .{script});
    defer testing.allocator.free(params);
    try testing.expectEqualStrings("{\"id\":7,\"result\":{\"scriptSource\":\"\",\"bytecode\":\"AGFzbQEAAAA=\"}}", try session.ask("Debugger.getScriptSource", params));
}

/// The text of a message made by hand. OWNED.
fn textOf(message: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(testing.allocator);
    try inspector_json.write(testing.allocator, &out, message);
    return out.toOwnedSlice(testing.allocator);
}

test "each kind of value in the binary form, and its text" {
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "\x00", "0" },
        .{ "\x17", "23" },
        .{ "\x18\x18", "24" },
        .{ "\x19\x01\x00", "256" },
        .{ "\x1a\x7f\xff\xff\xff", "2147483647" },
        .{ "\x1b\x00\x00\x00\x00\x00\x00\x00\x05", "5" },
        .{ "\x20", "-1" },
        .{ "\x3a\x7f\xff\xff\xff", "-2147483648" },
        .{ "\xfb\x3f\xf8\x00\x00\x00\x00\x00\x00", "1.5" },
        .{ "\xf5", "true" },
        .{ "\xf4", "false" },
        .{ "\xf6", "null" },
        .{ "\x60", "\"\"" },
        .{ "\x64a\"\\\n", "\"a\\\"\\\\\\n\"" },
        .{ "\x40", "\"\"" },
        .{ "\x44B\x00\xe9\x00", "\"B\\u00e9\"" },
        // Text in UTF-8, as an error's message may be: a character is an escape,
        // and what is no character is nothing.
        .{ "\x62\xc3\xa9", "\"\\u00e9\"" },
        .{ "\x64\xf0\x9f\x98\x80", "\"\\ud83d\\ude00\"" },
        .{ "\x63a\xffb", "\"ab\"" },
        .{ "\x62a\xc3", "\"a\"" },
        .{ "\x64\xe2\x28\xa1b", "\"b\"" },
        .{ "\x62\xc1\x81", "\"\"" },
        .{ "\xd6\x40", "\"\"" },
        .{ "\xd6\x41\x01", "\"AQ==\"" },
        .{ "\xd6\x43\x01\x02\x03", "\"AQID\"" },
        // Objects and arrays: in the byte string that says their size, tagged as
        // V8 tags it now and as it did, and bare.
        .{ "\xd8\x18\x5a\x00\x00\x00\x0a\xbf\x62id\x07\x61a\x9f\xff\xff", "{\"id\":7,\"a\":[]}" },
        .{ "\xd8\x5a\x00\x00\x00\x04\x9f\x01\x02\xff", "[1,2]" },
        .{ "\xbf\x60\xbf\xff\x61b\x9f\x9f\xff\xf6\xff\xff", "{\"\":{},\"b\":[[],null]}" },
    };
    for (cases) |case| {
        const text = try textOf(case[0]);
        defer testing.allocator.free(text);
        try testing.expectEqualStrings(case[1], text);
    }
}

test "a text is escaped the same wherever in it a character stands" {
    // Each character that is written its own way, at each place of a text longer
    // than two of the writer's steps, in both forms that a text has.
    const written = [_]struct { u8, []const u8 }{
        .{ '"', "\\\"" }, .{ '\\', "\\\\" }, .{ '\n', "\\n" }, .{ 0, "\\u0000" }, .{ 0x1f, "\\u001f" }, .{ ' ', " " }, .{ 0x7f, "\x7f" },
    };
    const length = 41;
    for (written) |case| for (0..length) |at| {
        var plain: [length]u8 = @splat('a');
        plain[at] = case[0];
        const expected = try std.fmt.allocPrint(testing.allocator, "\"{s}{s}{s}\"", .{ plain[0..at], case[1], plain[at + 1 ..] });
        defer testing.allocator.free(expected);
        const narrow = [_]u8{ 0x78, length } ++ plain;
        var units: [2 * length]u8 = @splat(0);
        for (plain, 0..) |unit, i| units[2 * i] = unit;
        const wide = [_]u8{ 0x58, 2 * length } ++ units;
        for ([_][]const u8{ &narrow, &wide }) |message| {
            const text = try textOf(message);
            defer testing.allocator.free(text);
            try testing.expectEqualStrings(expected, text);
        }
    };
}

test "a message of any depth is written" {
    const depth = 200_000;
    const message = try testing.allocator.alloc(u8, 2 * depth);
    defer testing.allocator.free(message);
    @memset(message[0..depth], 0x9f);
    @memset(message[depth..], 0xff);
    const text = try textOf(message);
    defer testing.allocator.free(text);
    try testing.expectEqual(2 * depth, text.len);
    try testing.expect(std.mem.allEqual(u8, text[0..depth], '['));
    try testing.expect(std.mem.allEqual(u8, text[depth..], ']'));
}

test "what is no message is refused, wherever it ends" {
    const content = "\xbf\x62id\x19\x01\x00\x61a\x9f\xd8\x18\x5a\x00\x00\x00\x02\x9f\xff\xfb\x3f\xf8\x00\x00\x00\x00\x00\x00\xd6\x42\x01\x02\xff" ++
        "\x61b\x44B\x00\xe9\x00\x61c\xf5\x61d\x21\xff";
    const message = "\xd8\x18\x5a\x00\x00\x00" ++ [_]u8{content.len} ++ content;
    for ([_][]const u8{ message, content }) |whole| {
        const text = try textOf(whole);
        defer testing.allocator.free(text);
        try testing.expectEqualStrings("{\"id\":256,\"a\":[[],1.5,\"AQI=\"],\"b\":\"B\\u00e9\",\"c\":true,\"d\":-2}", text);
        for (0..whole.len) |len| try testing.expectError(error.Malformed, textOf(whole[0..len]));
    }
    const others = [_][]const u8{
        message ++ "\x00", // Something after it.
        "\xff", // An end, of nothing.
        "\xbf\x61a\xff", // A name with no value.
        "\xbf\x01\x01\xff", // A name that is a number.
        "\x43abc", // UTF-16 of half a unit.
        "\x1a\x80\x00\x00\x00", // No int32.
        "\xd6\x61a", // Bytes that are a text.
        "\xd8\x18\x41\x00", // A byte string with no object and no array in it.
        "\xc0\x00", // Another tag.
        "\x7f\x61a\xff", // A text of no given length.
        "\x81\x00", // An array of a given length.
        "\xf7", // Undefined, which JSON has not.
    };
    for (others) |other| try testing.expectError(error.Malformed, textOf(other));
}

test "a long text is handed over in a few instructions for each of its characters, by V8 too, in a program that is not optimized (GitHub #2660)" {
    if (!supported) return error.SkipZigTest;
    // A thread-checked program has these lists as they are written (engine_build.zig `apartFlags`, GitHub #2715): 135 there.
    if (@import("builtin").sanitize_thread) return error.SkipZigTest;
    var session: Session = .{};
    try session.start();
    defer session.end();
    const length = 4_000_000;
    const expression = std.fmt.comptimePrint("'x'.repeat({d})", .{length});
    _ = try session.read(expression);
    var counter = try instruction_count.Counter.start();
    defer counter.deinit();
    const answer = try session.read(expression);
    const each = counter.read() / length;
    try testing.expect(answer.len > length);
    errdefer std.debug.print("{d} instructions for each character\n", .{each});
    // V8's list of bytes had them one at a time, each through five calls: some 200.
    try testing.expect(each <= 100);
}
